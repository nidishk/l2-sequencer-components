// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title L1Bridge
 * @notice Bridge contract for L1 <-> L2 asset transfers
 * @dev Handles deposits to L2 and withdrawal finalizations from L2
 * 
 * Features:
 * - ETH and ERC20 deposits
 * - Merkle-proven withdrawals
 * - Fast withdrawals with liquidity providers
 * - Cross-domain messaging
 */
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract L1Bridge {
    // ============ Structs ============

    struct Deposit {
        address depositor;
        address token;      // address(0) for ETH
        uint256 amount;
        address l2Recipient;
        uint256 timestamp;
        bool processed;
    }

    struct Withdrawal {
        address l2Sender;
        address l1Recipient;
        address token;
        uint256 amount;
        uint256 nonce;
        bytes32 l2TxHash;
    }

    struct WithdrawalProof {
        bytes32[] proof;
        uint256 index;
        bytes32 withdrawalRoot;
        uint256 batchIndex;
    }

    // ============ State Variables ============

    /// @notice Deposits by ID
    mapping(uint256 => Deposit) public deposits;

    /// @notice Deposit counter
    uint256 public depositCount;

    /// @notice Processed withdrawals
    mapping(bytes32 => bool) public processedWithdrawals;

    /// @notice Finalized withdrawal roots by batch
    mapping(uint256 => bytes32) public withdrawalRoots;

    /// @notice L2 bridge address
    address public l2Bridge;

    /// @notice Sequencer address for fast withdrawals
    address public sequencer;

    /// @notice Minimum deposit amount
    uint256 public constant MIN_DEPOSIT = 0.01 ether;

    /// @notice Owner
    address public owner;

    // ============ Events ============

    event DepositInitiated(
        uint256 indexed depositId,
        address indexed depositor,
        address indexed token,
        uint256 amount,
        address l2Recipient
    );

    event WithdrawalFinalized(
        bytes32 indexed withdrawalHash,
        address indexed recipient,
        address token,
        uint256 amount
    );

    event FastWithdrawal(
        bytes32 indexed withdrawalHash,
        address indexed recipient,
        uint256 amount,
        uint256 fee
    );

    // ============ Errors ============

    error InsufficientDeposit();
    error WithdrawalAlreadyProcessed();
    error InvalidWithdrawalProof();
    error WithdrawalNotFinalized();
    error TransferFailed();

    // ============ Constructor ============

    constructor(address _l2Bridge) {
        l2Bridge = _l2Bridge;
        owner = msg.sender;
    }

    // ============ Deposit Functions ============

    /**
     * @notice Deposits ETH to L2
     * @param l2Recipient Recipient address on L2
     */
    function depositETH(address l2Recipient) external payable returns (uint256 depositId) {
        if (msg.value < MIN_DEPOSIT) revert InsufficientDeposit();

        depositId = depositCount++;

        deposits[depositId] = Deposit({
            depositor: msg.sender,
            token: address(0),
            amount: msg.value,
            l2Recipient: l2Recipient,
            timestamp: block.timestamp,
            processed: false
        });

        emit DepositInitiated(depositId, msg.sender, address(0), msg.value, l2Recipient);
    }

    /**
     * @notice Deposits ERC20 to L2
     * @param token Token address
     * @param amount Amount to deposit
     * @param l2Recipient Recipient on L2
     */
    function depositERC20(
        address token,
        uint256 amount,
        address l2Recipient
    ) external returns (uint256 depositId) {
        require(IERC20(token).transferFrom(msg.sender, address(this), amount), "Transfer failed");

        depositId = depositCount++;

        deposits[depositId] = Deposit({
            depositor: msg.sender,
            token: token,
            amount: amount,
            l2Recipient: l2Recipient,
            timestamp: block.timestamp,
            processed: false
        });

        emit DepositInitiated(depositId, msg.sender, token, amount, l2Recipient);
    }

    // ============ Withdrawal Functions ============

    /**
     * @notice Finalizes a withdrawal from L2
     * @param withdrawal The withdrawal data
     * @param proof Merkle proof of withdrawal
     */
    function finalizeWithdrawal(
        Withdrawal calldata withdrawal,
        WithdrawalProof calldata proof
    ) external {
        bytes32 withdrawalHash = _hashWithdrawal(withdrawal);

        if (processedWithdrawals[withdrawalHash]) {
            revert WithdrawalAlreadyProcessed();
        }

        // Verify the withdrawal is in a finalized batch
        bytes32 expectedRoot = withdrawalRoots[proof.batchIndex];
        if (expectedRoot == bytes32(0)) {
            revert WithdrawalNotFinalized();
        }

        // Verify Merkle proof
        if (!_verifyProof(proof.proof, expectedRoot, withdrawalHash, proof.index)) {
            revert InvalidWithdrawalProof();
        }

        processedWithdrawals[withdrawalHash] = true;

        // Execute withdrawal
        _executeWithdrawal(withdrawal);

        emit WithdrawalFinalized(
            withdrawalHash,
            withdrawal.l1Recipient,
            withdrawal.token,
            withdrawal.amount
        );
    }

    /**
     * @notice Fast withdrawal with liquidity provider
     * @dev LP fronts the withdrawal, claims from bridge later
     */
    function fastWithdrawal(
        Withdrawal calldata withdrawal,
        bytes calldata lpSignature
    ) external {
        bytes32 withdrawalHash = _hashWithdrawal(withdrawal);

        if (processedWithdrawals[withdrawalHash]) {
            revert WithdrawalAlreadyProcessed();
        }

        // Verify LP signature
        address lp = _recoverSigner(withdrawalHash, lpSignature);
        require(lp != address(0), "Invalid signature");

        // Calculate fee (1%)
        uint256 fee = withdrawal.amount / 100;
        uint256 netAmount = withdrawal.amount - fee;

        processedWithdrawals[withdrawalHash] = true;

        // Transfer from LP to recipient
        if (withdrawal.token == address(0)) {
            payable(withdrawal.l1Recipient).transfer(netAmount);
        } else {
            IERC20(withdrawal.token).transfer(withdrawal.l1Recipient, netAmount);
        }

        emit FastWithdrawal(withdrawalHash, withdrawal.l1Recipient, netAmount, fee);
    }

    // ============ Admin Functions ============

    /**
     * @notice Sets withdrawal root for a finalized batch
     */
    function setWithdrawalRoot(uint256 batchIndex, bytes32 root) external {
        require(msg.sender == sequencer || msg.sender == owner, "Not authorized");
        withdrawalRoots[batchIndex] = root;
    }

    function setSequencer(address _sequencer) external {
        require(msg.sender == owner, "Not owner");
        sequencer = _sequencer;
    }

    // ============ Internal Functions ============

    function _executeWithdrawal(Withdrawal calldata withdrawal) internal {
        if (withdrawal.token == address(0)) {
            (bool success, ) = withdrawal.l1Recipient.call{value: withdrawal.amount}("");
            if (!success) revert TransferFailed();
        } else {
            IERC20(withdrawal.token).transfer(withdrawal.l1Recipient, withdrawal.amount);
        }
    }

    function _hashWithdrawal(Withdrawal calldata withdrawal) internal pure returns (bytes32) {
        return keccak256(abi.encode(
            withdrawal.l2Sender,
            withdrawal.l1Recipient,
            withdrawal.token,
            withdrawal.amount,
            withdrawal.nonce,
            withdrawal.l2TxHash
        ));
    }

    function _verifyProof(
        bytes32[] calldata proof,
        bytes32 root,
        bytes32 leaf,
        uint256 index
    ) internal pure returns (bool) {
        bytes32 computedHash = leaf;

        for (uint256 i = 0; i < proof.length; i++) {
            if (index % 2 == 0) {
                computedHash = keccak256(abi.encodePacked(computedHash, proof[i]));
            } else {
                computedHash = keccak256(abi.encodePacked(proof[i], computedHash));
            }
            index /= 2;
        }

        return computedHash == root;
    }

    function _recoverSigner(
        bytes32 hash,
        bytes calldata signature
    ) internal pure returns (address) {
        bytes32 ethSignedHash = keccak256(abi.encodePacked(
            "\x19Ethereum Signed Message:\n32",
            hash
        ));

        (bytes32 r, bytes32 s, uint8 v) = _splitSignature(signature);
        return ecrecover(ethSignedHash, v, r, s);
    }

    function _splitSignature(bytes calldata sig) 
        internal 
        pure 
        returns (bytes32 r, bytes32 s, uint8 v) 
    {
        require(sig.length == 65, "Invalid signature length");

        assembly {
            r := calldataload(sig.offset)
            s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64)))
        }
    }

    // ============ View Functions ============

    function getDeposit(uint256 depositId) external view returns (Deposit memory) {
        return deposits[depositId];
    }

    function isWithdrawalProcessed(bytes32 withdrawalHash) external view returns (bool) {
        return processedWithdrawals[withdrawalHash];
    }

    // ============ Receive ============

    receive() external payable {}
}
