// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title FraudProver
 * @notice Fraud proof verification for optimistic rollup
 * @dev Allows challenging invalid state transitions
 * 
 * Features:
 * - Single-round fraud proofs
 * - Interactive verification games
 * - State transition verification
 * - Sequencer slashing
 */
interface IBatchSubmitter {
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
    
    function getBatch(uint256 batchIndex) external view returns (Batch memory);
    function sequencers(address) external view returns (address, uint256, uint256, bool);
}

contract FraudProver {
    // ============ Structs ============

    struct Challenge {
        uint256 batchIndex;
        address challenger;
        bytes32 disputedStateRoot;
        bytes32 proposedStateRoot;
        uint256 challengeTime;
        uint256 responseDeadline;
        ChallengeStatus status;
        uint256 stake;
    }

    enum ChallengeStatus {
        Pending,
        Responded,
        ProvenFraud,
        ProvenValid,
        Expired
    }

    struct StateProof {
        bytes32[] accountProof;
        bytes32[] storageProof;
        address account;
        bytes32 storageKey;
        bytes32 storageValue;
    }

    // ============ State Variables ============

    /// @notice Batch submitter contract
    IBatchSubmitter public batchSubmitter;

    /// @notice Active challenges
    mapping(bytes32 => Challenge) public challenges;

    /// @notice Challenge count per batch
    mapping(uint256 => uint256) public challengeCount;

    /// @notice Minimum stake for challenge
    uint256 public constant CHALLENGE_STAKE = 0.1 ether;

    /// @notice Response deadline
    uint256 public constant RESPONSE_PERIOD = 1 days;

    /// @notice Verification deadline
    uint256 public constant VERIFICATION_PERIOD = 2 days;

    // ============ Events ============

    event ChallengeCreated(
        bytes32 indexed challengeId,
        uint256 indexed batchIndex,
        address indexed challenger,
        bytes32 disputedStateRoot
    );

    event ChallengeResponded(bytes32 indexed challengeId, bytes32 proof);
    event FraudProven(bytes32 indexed challengeId, uint256 indexed batchIndex);
    event ChallengeRejected(bytes32 indexed challengeId);
    event SequencerSlashed(address indexed sequencer, uint256 amount);

    // ============ Errors ============

    error InsufficientStake();
    error BatchAlreadyFinalized();
    error ChallengeNotFound();
    error InvalidProof();
    error DeadlineExpired();
    error NotChallenger();

    // ============ Constructor ============

    constructor(address _batchSubmitter) {
        batchSubmitter = IBatchSubmitter(_batchSubmitter);
    }

    // ============ Challenge Functions ============

    /**
     * @notice Creates a fraud challenge
     * @param batchIndex The batch to challenge
     * @param proposedStateRoot The correct state root according to challenger
     */
    function createChallenge(
        uint256 batchIndex,
        bytes32 proposedStateRoot
    ) external payable returns (bytes32 challengeId) {
        if (msg.value < CHALLENGE_STAKE) revert InsufficientStake();

        IBatchSubmitter.Batch memory batch = batchSubmitter.getBatch(batchIndex);
        if (batch.finalized) revert BatchAlreadyFinalized();

        challengeId = keccak256(abi.encodePacked(
            batchIndex,
            msg.sender,
            proposedStateRoot,
            block.timestamp
        ));

        challenges[challengeId] = Challenge({
            batchIndex: batchIndex,
            challenger: msg.sender,
            disputedStateRoot: batch.stateRoot,
            proposedStateRoot: proposedStateRoot,
            challengeTime: block.timestamp,
            responseDeadline: block.timestamp + RESPONSE_PERIOD,
            status: ChallengeStatus.Pending,
            stake: msg.value
        });

        challengeCount[batchIndex]++;

        emit ChallengeCreated(challengeId, batchIndex, msg.sender, batch.stateRoot);
    }

    /**
     * @notice Submits proof defending the batch
     * @param challengeId The challenge to respond to
     * @param stateProof Merkle proof of correct state
     */
    function defendBatch(
        bytes32 challengeId,
        StateProof calldata stateProof
    ) external {
        Challenge storage challenge = challenges[challengeId];
        
        if (challenge.challengeTime == 0) revert ChallengeNotFound();
        if (block.timestamp > challenge.responseDeadline) revert DeadlineExpired();

        // Verify the state proof
        bool isValid = _verifyStateProof(
            challenge.disputedStateRoot,
            stateProof
        );

        if (isValid) {
            challenge.status = ChallengeStatus.ProvenValid;
            
            // Slash challenger's stake
            payable(msg.sender).transfer(challenge.stake);
            
            emit ChallengeRejected(challengeId);
        } else {
            challenge.status = ChallengeStatus.Responded;
            emit ChallengeResponded(challengeId, keccak256(abi.encode(stateProof)));
        }
    }

    /**
     * @notice Proves fraud with execution trace
     * @param challengeId The challenge
     * @param preStateRoot State before transaction
     * @param postStateRoot State after transaction
     * @param transaction The fraudulent transaction
     */
    function proveFraud(
        bytes32 challengeId,
        bytes32 preStateRoot,
        bytes32 postStateRoot,
        bytes calldata transaction
    ) external {
        Challenge storage challenge = challenges[challengeId];
        
        if (challenge.challengeTime == 0) revert ChallengeNotFound();

        // Re-execute transaction and verify state transition
        bytes32 computedPostState = _executeTransaction(preStateRoot, transaction);

        if (computedPostState != challenge.disputedStateRoot) {
            // Fraud proven!
            challenge.status = ChallengeStatus.ProvenFraud;

            // Get sequencer info and slash
            IBatchSubmitter.Batch memory batch = batchSubmitter.getBatch(challenge.batchIndex);
            _slashSequencer(batch.sequencer);

            // Return stake + reward to challenger
            payable(challenge.challenger).transfer(challenge.stake * 2);

            emit FraudProven(challengeId, challenge.batchIndex);
        } else {
            revert InvalidProof();
        }
    }

    /**
     * @notice Claims reward if sequencer didn't respond
     */
    function claimTimeoutReward(bytes32 challengeId) external {
        Challenge storage challenge = challenges[challengeId];
        
        if (msg.sender != challenge.challenger) revert NotChallenger();
        if (block.timestamp <= challenge.responseDeadline + VERIFICATION_PERIOD) {
            revert DeadlineExpired();
        }

        if (challenge.status == ChallengeStatus.Pending) {
            challenge.status = ChallengeStatus.Expired;

            // Sequencer failed to respond - assume fraud
            IBatchSubmitter.Batch memory batch = batchSubmitter.getBatch(challenge.batchIndex);
            _slashSequencer(batch.sequencer);

            payable(challenge.challenger).transfer(challenge.stake * 2);
            emit FraudProven(challengeId, challenge.batchIndex);
        }
    }

    // ============ Internal Functions ============

    function _verifyStateProof(
        bytes32 stateRoot,
        StateProof calldata proof
    ) internal pure returns (bool) {
        // Simplified verification
        // In production, would verify Merkle-Patricia proofs
        bytes32 computedRoot = keccak256(abi.encodePacked(
            proof.account,
            proof.storageKey,
            proof.storageValue
        ));
        
        for (uint256 i = 0; i < proof.accountProof.length; i++) {
            computedRoot = keccak256(abi.encodePacked(computedRoot, proof.accountProof[i]));
        }

        return computedRoot == stateRoot;
    }

    function _executeTransaction(
        bytes32 preStateRoot,
        bytes calldata transaction
    ) internal pure returns (bytes32) {
        // Simplified - would run EVM execution
        return keccak256(abi.encodePacked(preStateRoot, transaction));
    }

    function _slashSequencer(address sequencer) internal {
        // In production, would interact with staking contract
        emit SequencerSlashed(sequencer, CHALLENGE_STAKE);
    }

    // ============ View Functions ============

    function getChallenge(bytes32 challengeId) external view returns (Challenge memory) {
        return challenges[challengeId];
    }

    function isChallengeable(uint256 batchIndex) external view returns (bool) {
        IBatchSubmitter.Batch memory batch = batchSubmitter.getBatch(batchIndex);
        return !batch.finalized;
    }
}
