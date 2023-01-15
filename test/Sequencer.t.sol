// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import "../src/sequencer/BatchSubmitter.sol";
import "../src/bridge/L1Bridge.sol";

contract BatchSubmitterTest is Test {
    BatchSubmitter public submitter;

    address public sequencer = address(0x1);
    address public user = address(0x2);

    function setUp() public {
        submitter = new BatchSubmitter();
        
        vm.deal(sequencer, 10 ether);
        vm.prank(sequencer);
        submitter.registerSequencer{value: 1 ether}();
    }

    function test_RegisterSequencer() public view {
        (address seq, uint256 bond, , bool isActive) = submitter.sequencers(sequencer);
        assertEq(seq, sequencer);
        assertEq(bond, 1 ether);
        assertTrue(isActive);
    }

    function test_SubmitBatch() public {
        vm.warp(block.timestamp + 2 hours);
        
        vm.prank(sequencer);
        uint256 batchId = submitter.submitBatch(
            bytes32(uint256(1)),
            bytes32(uint256(2)),
            0,
            100,
            bytes("compressed")
        );
        
        assertEq(batchId, 0);
        assertEq(submitter.batchCount(), 1);
    }

    function test_OnlySequencerCanSubmit() public {
        vm.warp(block.timestamp + 2 hours);
        
        vm.prank(user);
        vm.expectRevert();
        submitter.submitBatch(
            bytes32(uint256(1)),
            bytes32(uint256(2)),
            0,
            100,
            bytes("compressed")
        );
    }

    function test_GetBatch() public {
        vm.warp(block.timestamp + 2 hours);
        
        vm.prank(sequencer);
        submitter.submitBatch(
            bytes32(uint256(1)),
            bytes32(uint256(2)),
            0,
            100,
            bytes("compressed")
        );
        
        BatchSubmitter.Batch memory batch = submitter.getBatch(0);
        assertEq(batch.stateRoot, bytes32(uint256(1)));
    }

    function test_FinalizeBatch() public {
        vm.warp(block.timestamp + 2 hours);
        
        vm.prank(sequencer);
        submitter.submitBatch(
            bytes32(uint256(1)),
            bytes32(uint256(2)),
            0,
            100,
            bytes("compressed")
        );
        
        vm.warp(block.timestamp + 8 days);
        
        submitter.finalizeBatch(0);
        assertTrue(submitter.isBatchFinalized(0));
    }
}

contract L1BridgeTest is Test {
    L1Bridge public bridge;

    address public user = address(0x1);

    function setUp() public {
        bridge = new L1Bridge(address(0x2));
        vm.deal(user, 10 ether);
    }

    function test_DepositETH() public {
        vm.prank(user);
        uint256 depositId = bridge.depositETH{value: 1 ether}(user);
        
        assertEq(depositId, 0);
        assertEq(bridge.depositCount(), 1);
    }

    function test_MinDepositEnforced() public {
        vm.prank(user);
        vm.expectRevert();
        bridge.depositETH{value: 0.001 ether}(user);
    }

    function test_DepositCount() public {
        vm.startPrank(user);
        bridge.depositETH{value: 1 ether}(user);
        bridge.depositETH{value: 1 ether}(user);
        vm.stopPrank();
        
        assertEq(bridge.depositCount(), 2);
    }
}
