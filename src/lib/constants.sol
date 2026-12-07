// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @dev Pauses and unpauses the plugin. Held by the guardian.
bytes32 constant PAUSE_PERMISSION_ID = keccak256("PAUSE_PERMISSION");

/// @dev Changes a splitter's allocation weights. Held by the manager.
bytes32 constant SET_SETTINGS_PERMISSION_ID = keccak256("SET_SETTINGS_PERMISSION");

/// @dev Changes a stream's amount per epoch and epoch duration. Held by the manager.
bytes32 constant SET_RATE_PERMISSION_ID = keccak256("SET_RATE_PERMISSION");

/// @dev Changes an open fill's demand per fill. Held by the manager.
bytes32 constant SET_FILL_PERMISSION_ID = keccak256("SET_FILL_PERMISSION");

/// @dev Changes a stream's cap or a Merkle budget's allocation root. Held by the manager.
bytes32 constant SET_BUDGET_PERMISSION_ID = keccak256("SET_BUDGET_PERMISSION");

/// @dev Calls `trigger()` on the plugin
bytes32 constant TRIGGER_PERMISSION_ID = keccak256("TRIGGER_PERMISSION");

/// @dev Replaces the flow: its budget and its nodes. DAO only: an action can return arbitrary DAO actions.
bytes32 constant CONFIGURE_PERMISSION_ID = keccak256("CONFIGURE_PERMISSION");

/// @dev Starts a stream budget, and restarts it from zero
bytes32 constant CHECKPOINT_PERMISSION_ID = keccak256("CHECKPOINT_PERMISSION");

/// @dev Records the DAO's balance in a stream budget, which lets the stream resume after a
///      deposit. Held by the DAO and the manager.
bytes32 constant SYNC_PERMISSION_ID = keccak256("SYNC_PERMISSION");

/// @dev Records a Merkle claim; granted to the DAO, which executes it when the claim's budget commits
bytes32 constant RECORD_CLAIM_PERMISSION_ID = keccak256("RECORD_CLAIM_PERMISSION");

/// @dev Ratios are fractions of 1_000_000
uint256 constant RATIO_BASE = 1_000_000;
