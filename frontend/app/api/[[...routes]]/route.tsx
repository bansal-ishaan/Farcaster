/** @jsxImportSource frog/jsx */

import { Button, Frog, TextInput } from 'frog'
import { devtools } from 'frog/dev'
import { handle } from 'frog/next'
import { serveStatic } from 'frog/serve-static'
import { parseEther } from 'viem'

// --- Contract Info ---
// TODO: Replace with the real deployed Sepolia address once deployed
const CONTRACT_ADDRESS = '0x31aC898cEc7aa64565B82b165C20930366C8902B' 

const GLOWSTICK_ABI = [
  {
    "type": "function",
    "name": "bet",
    "inputs": [{"name": "_roundId", "type": "uint256"}, {"name": "_isUp", "type": "bool"}],
    "outputs": [],
    "stateMutability": "payable"
  },
  {
    "type": "function",
    "name": "faucet",
    "inputs": [],
    "outputs": [],
    "stateMutability": "nonpayable"
  }
] as const;

const app = new Frog({
  assetsPath: '/',
  basePath: '/api',
  title: 'GlowStick Bomb',
})

// --- 1. Main Welcome Frame ---
app.frame('/', (c) => {
  return c.res({
    image: (
      <div
        style={{
          alignItems: 'center',
          background: 'radial-gradient(circle at 50% 50%, #111111 0%, #000000 100%)',
          display: 'flex',
          flexDirection: 'column',
          height: '100%',
          justifyContent: 'center',
          width: '100%',
          fontFamily: 'sans-serif',
          color: 'white',
        }}
      >
        <h1 style={{ fontSize: 75, margin: 0, color: '#00ffcc', textShadow: '0 0 20px #00ffcc' }}>💣 GlowStick 💣</h1>
        <p style={{ fontSize: 40, marginTop: 20 }}>The 60-Second Volatility Bomb</p>
        <div style={{ display: 'flex', background: '#222', padding: '15px 30px', borderRadius: 20, marginTop: 30 }}>
          <span style={{ fontSize: 28, color: '#aaa' }}>Network: Ethereum Sepolia</span>
        </div>
      </div>
    ),
    intents: [
      <Button action="/play">🎮 Play Now</Button>,
      <Button.Transaction target="/faucet">💧 Get Test ETH</Button.Transaction>
    ],
  })
})

// --- 2. Play Area Frame ---
app.frame('/play', (c) => {
  return c.res({
    image: (
      <div
        style={{
          alignItems: 'center',
          background: 'radial-gradient(circle at 50% 50%, #1a1a2e 0%, #16213e 100%)',
          display: 'flex',
          flexDirection: 'column',
          height: '100%',
          justifyContent: 'center',
          width: '100%',
          fontFamily: 'sans-serif',
          color: 'white',
        }}
      >
        <h1 style={{ fontSize: 60, color: '#e94560', margin: 0 }}>Place Your Bet!</h1>
        <p style={{ fontSize: 35, marginTop: 20 }}>Will the ETH Price go UP or DOWN?</p>
        <p style={{ fontSize: 24, color: '#aaa', marginTop: 10 }}>Targeting the NEXT 60-Second Round</p>
      </div>
    ),
    intents: [
      <TextInput placeholder="Stake Amount (e.g., 0.01)" />,
      <Button.Transaction target="/bet/up">📈 UP</Button.Transaction>,
      <Button.Transaction target="/bet/down">📉 DOWN</Button.Transaction>,
      <Button action="/">⬅️ Back</Button>
    ],
  })
})

// --- 3. Faucet Transaction Handler ---
app.transaction('/faucet', (c) => {
  // Returns Sepolia Tx Calldata for the wallet to sign
  return c.contract({
    abi: GLOWSTICK_ABI,
    chainId: 'eip155:11155111', // Sepolia Chain ID
    functionName: 'faucet',
    to: CONTRACT_ADDRESS,
  })
})

// --- 4. Bet Transaction Handler ---
app.transaction('/bet/:direction', (c) => {
  const isUp = c.req.param('direction') === 'up'
  
  // NOTE: In production, we'd use viem publicClient to read `nextRoundId()`
  // Assuming '2' for demo prior to deployed linkage
  const roundId = 2n; 
  
  const inputText = c.inputText || "0.01"
  let betValue = 0n;
  try {
    betValue = parseEther(inputText)
  } catch(e) {
    betValue = parseEther("0.01") // Fallback
  }

  return c.contract({
    abi: GLOWSTICK_ABI,
    chainId: 'eip155:11155111',
    functionName: 'bet',
    args: [roundId, isUp],
    to: CONTRACT_ADDRESS,
    value: betValue
  })
})

devtools(app, { serveStatic })

export const GET = handle(app)
export const POST = handle(app)
