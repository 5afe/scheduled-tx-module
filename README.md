# ScheduledTxModule

A Safe module that enables scheduling transactions with time-based execution windows using EIP-712 signatures.

> ⚠️ **WARNING: This contract has NOT been audited. Use at your own risk.**

## Overview

The ScheduledTxModule allows Safe owners to pre-sign transactions that can only be executed within a specific time window. This is useful for:

- **Delayed execution**: Schedule transactions to execute at a future time
- **Time-bounded permissions**: Grant temporary execution rights that expire after a deadline
- **Automation**: Enable third parties to execute pre-authorized transactions within defined time constraints

## How It Works

1. **Sign**: Safe owner(s) create an EIP-712 signature authorizing a transaction with time constraints
2. **Wait**: Transaction cannot execute until `executeAfter` timestamp
3. **Execute**: Anyone can call `execute()` with the signature between `executeAfter` and `deadline`
4. **Expire**: Transaction becomes invalid after `deadline`

## Contract Interface

### execute()

```solidity
function execute(
    address safe,
    address to,
    uint256 value,
    bytes memory data,
    uint256 nonce,
    uint64 executeAfter,
    uint64 deadline,
    bytes memory signatures
) external
```

**Parameters:**
- `safe`: Address of the Safe contract
- `to`: Destination address for the transaction
- `value`: ETH amount to send (in wei)
- `data`: Transaction calldata
- `nonce`: Unique transaction identifier (prevents replay)
- `executeAfter`: Earliest execution timestamp (Unix timestamp)
- `deadline`: Latest execution timestamp (Unix timestamp)
- `signatures`: EIP-712 signature(s) from Safe owner(s)

**Reverts:**
- `TooEarly`: When `block.timestamp < executeAfter`
- `TransactionExpired`: When `block.timestamp > deadline`
- `AlreadyExecuted`: When nonce has been used
- `TransactionCancelled`: When the nonce has been cancelled by the Safe
- `ModuleTxFailed`: When Safe transaction execution fails

**Emits:** `Executed(address indexed safe, uint256 indexed nonce)`

Transactions are always executed with operation `CALL`. `DELEGATECALL` (for example `MultiSend`) is not supported.

### cancel()

```solidity
function cancel(uint256 nonce) external
```

Cancels a scheduled transaction so it can never be executed. Must be called by the Safe itself. Any `execute()` for that Safe and nonce will then revert with `TransactionCancelled`. Cancellation does not require the corresponding permit to have been signed on-chain.

**Parameters:**
- `nonce`: The nonce of the scheduled transaction to cancel

**Reverts:**
- `AlreadyExecuted`: When the nonce has already been executed for the caller

**Emits:** `Cancelled(address indexed safe, uint256 indexed nonce)`

### getScheduledTxHash()

```solidity
function getScheduledTxHash(
    address safe,
    address to,
    uint256 value,
    bytes memory data,
    uint256 nonce,
    uint64 executeAfter,
    uint64 deadline
) external view returns (bytes32)
```

Returns the EIP-712 hash that Safe owners sign for a scheduled transaction. Use it, with `getDomainSeparator()`, to check off-chain hashing against the contract.

## EIP-712 Type Definition

```solidity
ScheduledTxModule(
    address safe,
    address to,
    uint256 value,
    bytes data,
    uint256 nonce,
    uint64 executeAfter,
    uint64 deadline
)
```

**Domain Separator:**
```solidity
EIP712Domain(
    string name,           // "ScheduledTxModule"
    string version,        // "1"
    uint256 chainId,       // Current chain ID
    address verifyingContract  // Module address
)
```

The struct hash follows EIP-712, so `data` is hashed:

```solidity
keccak256(abi.encode(TYPEHASH, safe, to, value, keccak256(data), nonce, executeAfter, deadline))
```

### Test Vector

Backend and wallet implementations should reproduce these values (checked in `test_HashTestVector`):

| Input | Value |
|-------|-------|
| `chainId` | `11155111` |
| `verifyingContract` | `0x4444444444444444444444444444444444444444` |
| `safe` | `0x1111111111111111111111111111111111111111` |
| `to` | `0x2222222222222222222222222222222222222222` |
| `value` | `1000000000000000000` |
| `data` | `0xa9059cbb000000000000000000000000333333333333333333333333333333333333333300000000000000000000000000000000000000000000000000000000000003e8` |
| `nonce` | `42` |
| `executeAfter` | `1767225600` |
| `deadline` | `1767312000` |

| Output | Value |
|--------|-------|
| Type hash | `0xd8832b118a9a7ad1d5c4b83794a6222f4a14df97f19a6babc49f22ba732c8ae0` |
| Domain separator | `0xf6bc74ff95903cf7cba741b72631731c62d7ccde525666ac31d597b406b3bdae` |
| Hash to sign | `0xdbaa41a3dccfe01f609e6ad38e1dd95521389df8cc62f0a5c2c2677f4df16599` |

## Installation

### Using Forge

```bash
forge install 5afe/scheduled-tx-module
```

### Manual

```bash
git clone https://github.com/5afe/scheduled-tx-module.git
cd scheduled-tx-module
forge install
```

## Usage Example

### 1. Enable Module on Safe

First, enable the module on your Safe:

```solidity
safe.enableModule(scheduledTxModuleAddress);
```

### 2. Create EIP-712 Signature

```javascript
const domain = {
    name: "ScheduledTxModule",
    version: "1",
    chainId: chainId,
    verifyingContract: moduleAddress
};

const types = {
    ScheduledTxModule: [
        { name: "safe", type: "address" },
        { name: "to", type: "address" },
        { name: "value", type: "uint256" },
        { name: "data", type: "bytes" },
        { name: "nonce", type: "uint256" },
        { name: "executeAfter", type: "uint64" },
        { name: "deadline", type: "uint64" }
    ]
};

const value = {
    safe: safeAddress,
    to: recipientAddress,
    value: ethers.parseEther("1.0"),
    data: "0x",
    nonce: 0,
    executeAfter: Math.floor(Date.now() / 1000) + 3600, // 1 hour from now
    deadline: Math.floor(Date.now() / 1000) + 86400    // 24 hours from now
};

const signature = await signer.signTypedData(domain, types, value);
```

### 3. Execute Transaction

```solidity
scheduledTxModule.execute(
    safeAddress,
    recipientAddress,
    1 ether,
    "",
    0,
    executeAfter,
    deadline,
    signature
);
```

## Security Considerations

⚠️ **Important Security Notes:**

1. **Signature Validity**: Signatures remain valid even if Safe configuration changes (e.g., adding owners), as long as the original signer is still an owner
2. **Safe Binding**: Each permit names the Safe it is for, so it cannot be executed on another Safe, even one with the same owners
3. **Cancellation**: A Safe can cancel a pending scheduled transaction by calling `cancel(uint256 nonce)`. (Removing the signer or disabling the module also prevents execution, but affects all pending transactions.)
4. **Permissionless Execution**: Anyone can execute a properly signed transaction within the time window
5. **Nonce Management**: Nonces are per-Safe and non-sequential

## Development

### Build

```bash
forge build
```

### Test

```bash
forge test
```

### Test with Verbosity

```bash
forge test -vvv
```

### Format

```bash
forge fmt
```

### Gas Snapshots

```bash
forge snapshot
```

## Test Coverage

The project includes following tests:

- Basic ETH transfers
- ERC20 token transfers
- Time window enforcement (too early/expired)
- Replay protection
- Invalid signature rejection
- Cross-Safe replay protection, including Safes with shared owners
- Standard EIP-712 (`eth_signTypedData_v4`) signatures and a fixed hash test vector
- Module disable handling
- Safe configuration changes

## Foundry

This project uses **Foundry**, a blazing fast, portable and modular toolkit for Ethereum application development written in Rust.

### Foundry Documentation

https://book.getfoundry.sh/
