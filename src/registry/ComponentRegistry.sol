// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IDAO} from "@aragon/osx-commons-contracts/src/dao/IDAO.sol";
import {DaoAuthorizable} from "@aragon/osx-commons-contracts/src/permission/auth/DaoAuthorizable.sol";

/// @title ComponentRegistry
/// @notice Names the component implementations that recipes can clone. Entries are write-once,
///         so an id always means the same code and a recipe can't change under a vote.
/// @dev Maintained through a managing DAO's permissions (`REGISTER_PERMISSION_ID`)
contract ComponentRegistry is DaoAuthorizable {
    /// @notice Allows `register`. The managing DAO picks who holds it.
    bytes32 public constant REGISTER_PERMISSION_ID = keccak256("REGISTER_PERMISSION");

    /// @notice A new entry
    /// @param metadata The link to the component's metadata file (name, description, dependencies, settings)
    struct Registration {
        bytes32 id;
        address implementation;
        bytes metadata;
    }

    struct Entry {
        address implementation;
        bytes metadata;
    }

    /// @notice Registered components by id, e.g. "OpenFillAction@1"
    mapping(bytes32 id => Entry) public entries;

    /// @notice Emitted when a component implementation is registered
    event ComponentRegistered(bytes32 indexed id, address implementation, bytes metadata);

    /// @notice Thrown when the id is zero, which recipes use for "no component here"
    error InvalidId();

    /// @notice Thrown when the id already has an entry
    error AlreadyRegistered(bytes32 id);

    /// @notice Thrown when the implementation has no code
    error NotAContract(address implementation);

    /// @notice Thrown when no implementation is registered as the id
    error UnknownComponent(bytes32 id);

    /// @param _initial Registered at deployment, so the first set needs no proposal
    constructor(IDAO _managingDao, Registration[] memory _initial) DaoAuthorizable(_managingDao) {
        for (uint256 i; i < _initial.length; ++i) {
            _register(_initial[i]);
        }
    }

    /// @notice Registers an implementation under a new id. An id can't be registered twice.
    function register(Registration calldata _registration) external auth(REGISTER_PERMISSION_ID) {
        _register(_registration);
    }

    /// @notice The implementation registered as `_id`; reverts if there is none
    function implementation(bytes32 _id) external view returns (address _implementation) {
        _implementation = entries[_id].implementation;
        if (_implementation == address(0)) revert UnknownComponent(_id);
    }

    function _register(Registration memory _registration) internal {
        if (_registration.id == bytes32(0)) revert InvalidId();
        if (entries[_registration.id].implementation != address(0)) revert AlreadyRegistered(_registration.id);
        if (_registration.implementation.code.length == 0) revert NotAContract(_registration.implementation);

        entries[_registration.id] = Entry(_registration.implementation, _registration.metadata);
        emit ComponentRegistered(_registration.id, _registration.implementation, _registration.metadata);
    }
}
