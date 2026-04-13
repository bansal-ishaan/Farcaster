// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";

// Minimal Chainlink Interfaces to avoid massive dependency cloning
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function description() external view returns (string memory);
    function version() external view returns (uint256);
    function getRoundData(uint80 _roundId) external view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
    function latestRoundData() external view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface AutomationCompatibleInterface {
    function checkUpkeep(bytes calldata checkData) external returns (bool upkeepNeeded, bytes memory performData);
    function performUpkeep(bytes calldata performData) external;
}

contract GlowStick is Ownable, AutomationCompatibleInterface {
    
    // --- Constants & Config ---
    uint256 public constant ROUND_DURATION = 60 seconds; 
    uint256 public constant FEE_PERCENTAGE = 15; // 1.5% fee (divide by 1000)

    AggregatorV3Interface public immutable PRICE_FEED;

    // --- State Variables ---
    uint256 public currentRoundId;
    uint256 public nextRoundId;
    
    uint256 public treasuryFees; // Accumulated fees for the owner

    enum RoundStatus { Open, Locked, Resolved }

    struct Round {
        uint256 startTime;
        int256 startPrice;
        int256 endPrice;
        uint256 upPool;
        uint256 downPool;
        RoundStatus status;
        bool priceWentUp;
    }

    mapping(uint256 => Round) public rounds;
    
    // Tracks user bets: roundId => user => isUp => amount
    mapping(uint256 => mapping(address => mapping(bool => uint256))) public bets;
    
    // Faucet tracking
    mapping(address => bool) public hasUsedFaucet;
    uint256 public constant FAUCET_AMOUNT = 0.05 ether;

    // --- Events ---
    event RoundStarted(uint256 indexed roundId, int256 startPrice);
    event RoundResolved(uint256 indexed roundId, int256 startPrice, int256 endPrice, bool isUp);
    event BetPlaced(address indexed user, uint256 indexed roundId, bool isUp, uint256 amount);
    event Claimed(address indexed user, uint256 indexed roundId, uint256 amount);
    
    // pass the price feed address (Sepolia ETH/USD: 0x694AA1769357215DE4FAC081bf1f309aDC325306)
    constructor(address _priceFeedAddress) Ownable(msg.sender) {
        PRICE_FEED = AggregatorV3Interface(_priceFeedAddress);
        currentRoundId = 1;
        nextRoundId = 2; // Users bet on nextRoundId while currentRoundId is running
        
        // Initialize the first round
        (, int256 price, , , ) = PRICE_FEED.latestRoundData();
        rounds[currentRoundId] = Round({
            startTime: block.timestamp,
            startPrice: price,
            endPrice: 0,
            upPool: 0,
            downPool: 0,
            status: RoundStatus.Locked, // The active bomb is locked from new bets
            priceWentUp: false
        });
        
        rounds[nextRoundId].status = RoundStatus.Open;
        emit RoundStarted(currentRoundId, price);
    }

    // --- Betting Function ---
    // Users bet on `nextRoundId` (The bomb that explodes *after* the current one)
    function bet(uint256 _roundId, bool _isUp) external payable {
        require(msg.value > 0, "Bet amount must be > 0");
        require(_roundId == nextRoundId, "Can only bet on the next upcoming round");
        require(rounds[_roundId].status == RoundStatus.Open, "Round is not open for betting");

        if (_isUp) {
            rounds[_roundId].upPool += msg.value;
        } else {
            rounds[_roundId].downPool += msg.value;
        }

        bets[_roundId][msg.sender][_isUp] += msg.value;

        emit BetPlaced(msg.sender, _roundId, _isUp, msg.value);
    }

    // --- Automation / Resolution Functions ---
    // Chainlink Keepers check this every block to see if 60 seconds have passed
    function checkUpkeep(bytes calldata /* checkData */) external view override returns (bool upkeepNeeded, bytes memory performData) {
        upkeepNeeded = (block.timestamp >= rounds[currentRoundId].startTime + ROUND_DURATION);
        performData = "";
    }

    // Triggered automatically by Chainlink when checkUpkeep is true
    function performUpkeep(bytes calldata /* performData */) external override {
        // Re-validate just in case
        require(block.timestamp >= rounds[currentRoundId].startTime + ROUND_DURATION, "Round duration not yet passed");
        require(rounds[currentRoundId].status == RoundStatus.Locked, "Current round already resolved");

        _resolveCurrentRoundAndStartNext();
    }

    // Can also be called manually by anyone if Automation fails
    function manualResolve() external {
        require(block.timestamp >= rounds[currentRoundId].startTime + ROUND_DURATION, "Round not finished");
        require(rounds[currentRoundId].status == RoundStatus.Locked, "already resolved");
        _resolveCurrentRoundAndStartNext();
    }

    function _resolveCurrentRoundAndStartNext() internal {
        // 1. Fetch final price for current round
        (, int256 finalPrice, , , ) = PRICE_FEED.latestRoundData();
        
        Round storage current = rounds[currentRoundId];
        current.endPrice = finalPrice;
        current.status = RoundStatus.Resolved;
        
        // Determine outcome
        current.priceWentUp = current.endPrice > current.startPrice;
        
        emit RoundResolved(currentRoundId, current.startPrice, current.endPrice, current.priceWentUp);

        // 2. Start the next round
        currentRoundId = nextRoundId;
        nextRoundId += 1;

        Round storage newlyActive = rounds[currentRoundId];
        newlyActive.startTime = block.timestamp;
        newlyActive.startPrice = finalPrice; // Current final price is the next round's start price
        newlyActive.status = RoundStatus.Locked; // Lock from further betting
        
        // Initialize the round *after* next to receive bets
        rounds[nextRoundId].status = RoundStatus.Open;
        
        emit RoundStarted(currentRoundId, newlyActive.startPrice);
    }

    // --- Claiming Functions ---
    function claim(uint256 _roundId) external {
        Round storage r = rounds[_roundId];
        require(r.status == RoundStatus.Resolved, "Round not resolved yet");
        
        bool userBetUp = r.priceWentUp; // Did the user correctly predict the outcome?
        uint256 userBetAmount = bets[_roundId][msg.sender][userBetUp];
        require(userBetAmount > 0, "No winning bet to claim for this round");

        // Clear their bet to prevent re-entrancy / double claiming
        bets[_roundId][msg.sender][userBetUp] = 0;

        uint256 payout = calculatePayout(_roundId, userBetAmount, userBetUp);
        
        (bool success, ) = msg.sender.call{value: payout}("");
        require(success, "Payout failed");

        emit Claimed(msg.sender, _roundId, payout);
    }

    function calculatePayout(uint256 _roundId, uint256 _userAmount, bool _winnerSideIsUp) public returns (uint256) {
        Round memory r = rounds[_roundId];
        
        uint256 winningPool = _winnerSideIsUp ? r.upPool : r.downPool;
        uint256 losingPool = _winnerSideIsUp ? r.downPool : r.upPool;

        if (losingPool == 0) {
            // No losers, just return the exact wager (no fee taken)
            return _userAmount;
        }

        // Apply Stability Fee to the losing pool
        uint256 fee = (losingPool * FEE_PERCENTAGE) / 1000;
        uint256 remainingLoserPool = losingPool - fee;
        
        // Add fee to treasury state (can be optimized but doing it here for simplicity)
        treasuryFees += (fee * _userAmount) / winningPool;

        // Payout = Original Wager + Proportional share of the losing pool (after fee)
        uint256 profitShare = (remainingLoserPool * _userAmount) / winningPool;
        return _userAmount + profitShare;
    }

    // --- Faucet ---
    // Anyone can call this to get a tiny amount of ETH to play, but ONLY ONCE.
    // In production (Frame), we would add an owner-only signed check to prevent sybil bots.
    function faucet() external {
        require(!hasUsedFaucet[msg.sender], "Faucet already used");
        require(address(this).balance >= FAUCET_AMOUNT, "Faucet empty");
        
        hasUsedFaucet[msg.sender] = true;
        (bool success, ) = msg.sender.call{value: FAUCET_AMOUNT}("");
        require(success, "Faucet transfer failed");
    }

    // --- Admin ---
    function withdrawFees() external onlyOwner {
        uint256 amount = treasuryFees;
        treasuryFees = 0;
        (bool success, ) = owner().call{value: amount}("");
        require(success, "Withdraw failed");
    }

    // Fallback to fund the faucet
    receive() external payable {}
}
