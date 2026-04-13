// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "../src/GlowStick.sol";
import "./MockV3Aggregator.sol";

contract GlowStickTest is Test {
    GlowStick public game;
    MockV3Aggregator public mockPriceFeed;

    address public alice = address(0x1);
    address public bob = address(0x2);

    function setUp() public {
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);

        // Start ETH price at $3,000 (with 8 decimals from Chainlink)
        mockPriceFeed = new MockV3Aggregator(8, 3000 * 1e8);
        
        // Deploy main contract
        game = new GlowStick(address(mockPriceFeed));
    }

    function test_InitialState() public {
        // Round 1 should be locked
        ( , , , , , GlowStick.RoundStatus status, ) = game.rounds(1);
        assertEq(uint(status), uint(GlowStick.RoundStatus.Locked));

        // Round 2 should be open
        ( , , , , , GlowStick.RoundStatus nextStatus, ) = game.rounds(2);
        assertEq(uint(nextStatus), uint(GlowStick.RoundStatus.Open));
    }

    function test_Betting() public {
        // Alice bets UP on Round 2
        vm.prank(alice);
        game.bet{value: 1 ether}(2, true);

        // Bob bets DOWN on Round 2
        vm.prank(bob);
        game.bet{value: 2 ether}(2, false);

        ( , , , uint256 upPool, uint256 downPool, , ) = game.rounds(2);
        assertEq(upPool, 1 ether);
        assertEq(downPool, 2 ether);
        
        assertEq(game.bets(2, alice, true), 1 ether);
        assertEq(game.bets(2, bob, false), 2 ether);
    }

    function test_RevertWhen_BetOnWrongRound() public {
        vm.prank(alice);
        // Can only bet on next upcoming round (2), not the live one (1)
        vm.expectRevert("Can only bet on the next upcoming round");
        game.bet{value: 1 ether}(1, true);
    }

    function test_AutomationCheckUpkeep() public {
        // Initially, checkUpkeep is false
        (bool upkeepNeeded, ) = game.checkUpkeep("");
        assertFalse(upkeepNeeded);

        // Fast forward 60 seconds
        vm.warp(block.timestamp + 60 seconds);

        // Now it should be true
        (upkeepNeeded, ) = game.checkUpkeep("");
        assertTrue(upkeepNeeded);
    }

    function test_ResolveRoundAndPayouts() public {
        // 1. Place bets for Round 2
        vm.prank(alice);
        game.bet{value: 1 ether}(2, true);

        vm.prank(bob);
        game.bet{value: 1 ether}(2, false);

        // 2. Fast forward 60 seconds so Round 1 explosions and Round 2 becomes the live bomb
        vm.warp(block.timestamp + 60 seconds);
        game.performUpkeep(""); // This resolves Round 1, starts Round 2 counting down

        // Round 2 is now locked, Round 3 is open
        assertEq(game.currentRoundId(), 2);
        assertEq(game.nextRoundId(), 3);

        // 3. Fast forward another 60 seconds for Round 2 to finish
        vm.warp(block.timestamp + 60 seconds);

        // Set the new price to $3,500 (It went UP)
        mockPriceFeed.updateAnswer(3500 * 1e8);
        
        // Trigger resolution for Round 2
        game.performUpkeep("");

        // 4. Verification Check
        ( , int256 rStart, int256 rEnd, , , GlowStick.RoundStatus status, bool wentUp) = game.rounds(2);
        assertEq(uint(status), uint(GlowStick.RoundStatus.Resolved));
        assertEq(rStart, 3000 * 1e8);
        assertEq(rEnd, 3500 * 1e8);
        assertTrue(wentUp); // Price went UP so Alice wins

        // 5. Alice Claims her winnings
        uint256 aliceBalanceBefore = alice.balance;
        
        vm.prank(alice);
        game.claim(2);

        uint256 aliceBalanceAfter = alice.balance;

        // Alice stakes 1 ETH. Winning pool = 1 ETH. Losing pool = 1 ETH.
        // Fee is 1.5% of losing pool = 0.015 ETH.
        // Remaining losing pool = 0.985 ETH.
        // Total Payout = 1 ETH (stake) + 0.985 ETH = 1.985 ETH.
        assertEq(aliceBalanceAfter - aliceBalanceBefore, 1.985 ether);
        
        // Treasury should have 0.015 ETH
        assertEq(game.treasuryFees(), 0.015 ether);
    }
}
