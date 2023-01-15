# L2 Sequencer Components

Core smart contract infrastructure for Layer 2 optimistic rollup sequencers.

## 🏗️ Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                     L2 SEQUENCER STACK                           │
├─────────────────┬───────────────────┬───────────────────────────┤
│   SEQUENCER     │   FRAUD PROOFS    │       BRIDGE              │
├─────────────────┼───────────────────┼───────────────────────────┤
│ BatchSubmitter  │ FraudProver       │ L1Bridge                  │
│ - Batch posting │ - Challenge sys   │ - ETH/ERC20 deposits      │
│ - State roots   │ - State proofs    │ - Merkle withdrawals      │
│ - Sequencer mgmt│ - Slashing        │ - Fast withdrawals        │
└─────────────────┴───────────────────┴───────────────────────────┘
```

## ✨ Features

### BatchSubmitter
- Compressed batch submission to L1
- Sequencer registration with bonding
- Data availability commitments
- 7-day finalization window

### FraudProver
- Challenge creation with stake
- State transition verification
- Sequencer slashing on fraud
- Timeout-based rewards

### L1Bridge
- ETH and ERC20 deposits
- Merkle-proven withdrawals
- Fast withdrawals with LPs
- Cross-domain messaging

## 🚀 Quick Start

```bash
# Clone
git clone https://github.com/nidishk/l2-sequencer-components.git
cd l2-sequencer-components

# Build
forge build

# Test
forge test -vvv
```

## 📁 Project Structure

```
├── src/
│   ├── sequencer/
│   │   └── BatchSubmitter.sol    # L1 batch submission
│   ├── fraud/
│   │   └── FraudProver.sol       # Fraud proof system
│   └── bridge/
│       └── L1Bridge.sol          # L1-L2 bridge
└── test/
    └── unit/
```

## 🔧 Usage

### Submitting Batches

```solidity
// Register as sequencer
batchSubmitter.registerSequencer{value: 1 ether}();

// Submit batch
batchSubmitter.submitBatch(
    stateRoot,
    transactionsRoot,
    l2BlockStart,
    l2BlockEnd,
    compressedData
);
```

### Challenging Batches

```solidity
// Create challenge
bytes32 challengeId = fraudProver.createChallenge{value: 0.1 ether}(
    batchIndex,
    correctStateRoot
);

// Prove fraud
fraudProver.proveFraud(
    challengeId,
    preStateRoot,
    postStateRoot,
    fraudulentTx
);
```

### Bridge Operations

```solidity
// Deposit ETH to L2
bridge.depositETH{value: 1 ether}(l2Recipient);

// Finalize withdrawal from L2
bridge.finalizeWithdrawal(withdrawal, proof);
```

## ⏱️ Timeline

| Phase | Duration |
|-------|----------|
| Batch Submission | Immediate |
| Fraud Proof Window | 7 days |
| Finalization | After window |
| Withdrawal | After finalization |

## 🔐 Security

- Sequencer bonds prevent spam
- Fraud proofs enable trustless operation
- Multi-sig for critical parameters
- Slashing for malicious behavior

## 📄 License

MIT

## 📚 References

- [Optimism Spec](https://github.com/ethereum-optimism/optimism)
- [Arbitrum Docs](https://docs.arbitrum.io/)
