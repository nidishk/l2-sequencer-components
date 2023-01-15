// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title BatchSubmitter
 * @notice L1 contract for submitting L2 transaction batches
 * @dev Core component of optimistic rollup sequencer infrastructure
 * 
 * Features:
 * - Compressed batch submission
 * - Sequencer rotation
 * - Data availability commitments
 * - Batch verification hooks
 */
contract BatchSubmitter {
    // ============ Structs ============

    struct Batch {
        uint256 batchIndex;
        bytes32 stateRoot;
        bytes32 transactionsRoot;
        uint256 blockNumber;
        uint256 timestamp;
        address sequencer;
        uint256 l2BlockStart;
        uint256 l2BlockEnd;
        bool finalized;
    }

    struct SequencerConfig {
        address sequencer;
        uint256 bond;
        uint256 activeSince;
        bool isActive;
    }

    // ============ State Variables ============

    /// @notice Total batches submitted
    uint256 public batchCount;

    /// @notice Batches by index
    mapping(uint256 => Batch) public batches;

    /// @notice Registered sequencers
    mapping(address => SequencerConfig) public sequencers;

    /// @notice Current active sequencer
    address public activeSequencer;

    /// @notice Minimum bond required
    uint256 public constant MIN_BOND = 1 ether;

    /// @notice Fraud proof window (7 days)
    uint256 public constant FRAUD_PROOF_WINDOW = 7 days;

    /// @notice Batch submission interval
    uint256 public batchInterval = 1 hours;

    /// @notice Last batch timestamp
    uint256 public lastBatchTime;

    /// @notice Owner
    address public owner;

    // ============ Events ============

    event BatchSubmitted(
        uint256 indexed batchIndex,
        bytes32 indexed stateRoot,
        bytes32 transactionsRoot,
        address indexed sequencer,
        uint256 l2BlockStart,
        uint256 l2BlockEnd
    );

    event BatchFinalized(uint256 indexed batchIndex);
    event SequencerRegistered(address indexed sequencer, uint256 bond);
    event SequencerSlashed(address indexed sequencer, uint256 amount);
    event SequencerRotated(address indexed oldSequencer, address indexed newSequencer);

    // ============ Errors ============

    error NotSequencer();
    error InsufficientBond();
    error BatchTooEarly();
    error InvalidBatchOrder();
    error BatchNotFinalized();
    error SequencerNotActive();

    // ============ Modifiers ============

    modifier onlySequencer() {
        if (msg.sender != activeSequencer) revert NotSequencer();
        _;
    }

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    // ============ Constructor ============

    constructor() {
        owner = msg.sender;
    }

    // ============ Sequencer Management ============

    /**
     * @notice Registers as a sequencer
     */
    function registerSequencer() external payable {
        if (msg.value < MIN_BOND) revert InsufficientBond();

        sequencers[msg.sender] = SequencerConfig({
            sequencer: msg.sender,
            bond: msg.value,
            activeSince: block.timestamp,
            isActive: true
        });

        // Set as active if first sequencer
        if (activeSequencer == address(0)) {
            activeSequencer = msg.sender;
        }

        emit SequencerRegistered(msg.sender, msg.value);
    }

    /**
     * @notice Rotates to a new sequencer
     */
    function rotateSequencer(address newSequencer) external onlyOwner {
        require(sequencers[newSequencer].isActive, "Not registered");
        
        address oldSequencer = activeSequencer;
        activeSequencer = newSequencer;
        
        emit SequencerRotated(oldSequencer, newSequencer);
    }

    // ============ Batch Submission ============

    /**
     * @notice Submits a new batch
     * @param stateRoot The L2 state root after batch
     * @param transactionsRoot Merkle root of transactions
     * @param l2BlockStart First L2 block in batch
     * @param l2BlockEnd Last L2 block in batch
     * @param compressedData Compressed transaction data
     */
    function submitBatch(
        bytes32 stateRoot,
        bytes32 transactionsRoot,
        uint256 l2BlockStart,
        uint256 l2BlockEnd,
        bytes calldata compressedData
    ) external onlySequencer returns (uint256 batchIndex) {
        // Validate timing
        if (block.timestamp < lastBatchTime + batchInterval) {
            revert BatchTooEarly();
        }

        // Validate order
        if (batchCount > 0) {
            Batch storage lastBatch = batches[batchCount - 1];
            if (l2BlockStart != lastBatch.l2BlockEnd + 1) {
                revert InvalidBatchOrder();
            }
        }

        batchIndex = batchCount++;

        batches[batchIndex] = Batch({
            batchIndex: batchIndex,
            stateRoot: stateRoot,
            transactionsRoot: transactionsRoot,
            blockNumber: block.number,
            timestamp: block.timestamp,
            sequencer: msg.sender,
            l2BlockStart: l2BlockStart,
            l2BlockEnd: l2BlockEnd,
            finalized: false
        });

        lastBatchTime = block.timestamp;

        // Store compressed data for data availability
        // In production, this would use EIP-4844 blobs
        _storeDataAvailability(batchIndex, compressedData);

        emit BatchSubmitted(
            batchIndex,
            stateRoot,
            transactionsRoot,
            msg.sender,
            l2BlockStart,
            l2BlockEnd
        );
    }

    /**
     * @notice Finalizes a batch after fraud proof window
     */
    function finalizeBatch(uint256 batchIndex) external {
        Batch storage batch = batches[batchIndex];
        
        require(!batch.finalized, "Already finalized");
        require(
            block.timestamp >= batch.timestamp + FRAUD_PROOF_WINDOW,
            "Fraud proof window active"
        );

        batch.finalized = true;
        emit BatchFinalized(batchIndex);
    }

    // ============ Data Availability ============

    /// @notice Stored batch data hashes
    mapping(uint256 => bytes32) public batchDataHashes;

    function _storeDataAvailability(uint256 batchIndex, bytes calldata data) internal {
        batchDataHashes[batchIndex] = keccak256(data);
    }

    /**
     * @notice Verifies data availability for a batch
     */
    function verifyDataAvailability(
        uint256 batchIndex,
        bytes calldata data
    ) external view returns (bool) {
        return batchDataHashes[batchIndex] == keccak256(data);
    }

    // ============ View Functions ============

    function getBatch(uint256 batchIndex) external view returns (Batch memory) {
        return batches[batchIndex];
    }

    function getLatestBatch() external view returns (Batch memory) {
        require(batchCount > 0, "No batches");
        return batches[batchCount - 1];
    }

    function isBatchFinalized(uint256 batchIndex) external view returns (bool) {
        return batches[batchIndex].finalized;
    }

    function getTimeUntilFinalization(uint256 batchIndex) external view returns (uint256) {
        Batch storage batch = batches[batchIndex];
        uint256 finalizeTime = batch.timestamp + FRAUD_PROOF_WINDOW;
        if (block.timestamp >= finalizeTime) return 0;
        return finalizeTime - block.timestamp;
    }
}
