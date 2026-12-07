// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {DaoUnauthorized} from "@aragon/osx-commons-contracts/src/permission/auth/auth.sol";
import {StreamBudget} from "../src/budgets/StreamBudget.sol";
import {MerkleClaimBudget} from "../src/budgets/MerkleClaimBudget.sol";
import {OpenFillAction} from "../src/actions/OpenFillAction.sol";
import {WeightSplitter} from "../src/splitters/WeightSplitter.sol";
import {
    SET_SETTINGS_PERMISSION_ID,
    SET_RATE_PERMISSION_ID,
    SET_FILL_PERMISSION_ID,
    SET_BUDGET_PERMISSION_ID,
    CONFIGURE_PERMISSION_ID
} from "../src/lib/constants.sol";
import {Fixture} from "./helpers/Fixture.sol";

contract ComponentPermissionsTest is Fixture {
    /// Grant each permission in isolation, including the old blanket settings permission.
    /// Only the intended setters may succeed; CONFIGURE must not authorize component setters.
    function test_PermissionsAuthorizeOnlyTheirOwnSetters() public {
        StreamBudget _budget = _deployBudget(RATE, STREAM_CAP);
        OpenFillAction _fill = _deployAction(_budget);
        MerkleClaimBudget _merkle = _deployMerkle(tokenA, bytes32(0));
        uint32[] memory _weights = new uint32[](2);
        (_weights[0], _weights[1]) = (500_000, 500_000);
        WeightSplitter _splitter = _deployWeightSplitter(_weights);

        bytes32[5] memory _permissions = [
            SET_RATE_PERMISSION_ID,
            SET_FILL_PERMISSION_ID,
            SET_BUDGET_PERMISSION_ID,
            SET_SETTINGS_PERMISSION_ID,
            CONFIGURE_PERMISSION_ID
        ];
        address[5] memory _targets =
            [address(_budget), address(_budget), address(_fill), address(_merkle), address(_splitter)];
        bytes32[5] memory _required = [
            SET_RATE_PERMISSION_ID,
            SET_BUDGET_PERMISSION_ID,
            SET_FILL_PERMISSION_ID,
            SET_BUDGET_PERMISSION_ID,
            SET_SETTINGS_PERMISSION_ID
        ];
        bytes[5] memory _calls = [
            abi.encodeCall(StreamBudget.setRate, (2 * RATE, EPOCH)),
            abi.encodeCall(StreamBudget.setMaxBudget, (STREAM_CAP / 2)),
            abi.encodeCall(OpenFillAction.setDemandPerFill, (DEMAND + 1)),
            abi.encodeCall(MerkleClaimBudget.setRoot, (bytes32(uint256(1)))),
            abi.encodeCall(WeightSplitter.setWeights, (_weights))
        ];

        for (uint256 i; i < _permissions.length; ++i) {
            for (uint256 j; j < _targets.length; ++j) {
                dao.grant(_targets[j], alice, _permissions[i]);
                vm.prank(alice);
                (bool _success, bytes memory _result) = _targets[j].call(_calls[j]);
                assertEq(_success, _permissions[i] == _required[j], "permission must match the setter");
                if (!_success) {
                    assertEq(
                        _result,
                        abi.encodeWithSelector(DaoUnauthorized.selector, address(dao), _targets[j], alice, _required[j])
                    );
                }
                dao.revoke(_targets[j], alice, _permissions[i]);
            }
        }
    }

    /// Sharing SET_BUDGET between budget types does not grant authority on another instance.
    function test_BudgetPermissionIsScopedToItsTarget() public {
        StreamBudget _budget = _deployBudget(RATE, STREAM_CAP);
        MerkleClaimBudget _merkle = _deployMerkle(tokenA, bytes32(0));
        dao.grant(address(_budget), alice, SET_BUDGET_PERMISSION_ID);

        vm.prank(alice);
        _budget.setMaxBudget(STREAM_CAP / 2);
        vm.expectRevert(
            abi.encodeWithSelector(
                DaoUnauthorized.selector, address(dao), address(_merkle), alice, SET_BUDGET_PERMISSION_ID
            )
        );
        vm.prank(alice);
        _merkle.setRoot(bytes32(uint256(1)));
    }
}
