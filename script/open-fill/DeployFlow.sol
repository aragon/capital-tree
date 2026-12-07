// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {DAO} from "@aragon/osx/core/dao/DAO.sol";
import {ProxyLib} from "@aragon/osx-commons-contracts/src/utils/deployment/ProxyLib.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {CapitalTreePlugin} from "../../src/CapitalTreePlugin.sol";
import {StreamBudget} from "../../src/budgets/StreamBudget.sol";
import {OpenFillAction} from "../../src/actions/OpenFillAction.sol";
import {KeepAction} from "../../src/actions/KeepAction.sol";
import {GenericFillSolver} from "../../src/solvers/GenericFillSolver.sol";
import {Node} from "../../src/lib/types.sol";
import {
    TRIGGER_PERMISSION_ID,
    CONFIGURE_PERMISSION_ID,
    PAUSE_PERMISSION_ID,
    SET_RATE_PERMISSION_ID,
    SET_FILL_PERMISSION_ID,
    SET_BUDGET_PERMISSION_ID,
    CHECKPOINT_PERMISSION_ID,
    SYNC_PERMISSION_ID
} from "../../src/lib/constants.sol";

/// @dev Shared in-memory fixture: stream -> OpenFill -> Keep. No broadcast.
abstract contract DeployFlow is Script {
    address internal constant ADMIN = address(0xA11CE);
    uint256 public constant EPOCH = 1 hours;

    struct Deployment {
        DAO dao;
        CapitalTreePlugin plugin;
        StreamBudget budget;
        OpenFillAction action;
        GenericFillSolver solver;
        IERC20 sell;
        IERC20 buy;
    }

    /// @dev Fund the DAO and sync the budget afterwards, then let one epoch accrue.
    function _deploy(IERC20 sell, IERC20 buy, uint256 amount, uint256 demand, address operator)
        internal
        returns (Deployment memory d)
    {
        vm.startPrank(ADMIN);
        d.dao = DAO(
            payable(ProxyLib.deployUUPSProxy(
                    address(new DAO()), abi.encodeCall(DAO.initialize, ("", ADMIN, address(0), ""))
                ))
        );
        d.sell = sell;
        d.buy = buy;
        d.budget = StreamBudget(
            ProxyLib.deployMinimalProxy(
                address(new StreamBudget()),
                abi.encodeCall(
                    StreamBudget.initialize, (d.dao, new address[](0), abi.encode(sell, amount, amount, EPOCH))
                )
            )
        );
        address[] memory deps = new address[](1);
        deps[0] = address(d.budget);
        d.action = OpenFillAction(
            ProxyLib.deployMinimalProxy(
                address(new OpenFillAction()),
                abi.encodeCall(OpenFillAction.initialize, (d.dao, deps, abi.encode(buy, demand)))
            )
        );
        KeepAction keep = KeepAction(
            ProxyLib.deployMinimalProxy(
                address(new KeepAction()), abi.encodeCall(KeepAction.initialize, (d.dao, new address[](0), ""))
            )
        );
        Node[] memory nodes = new Node[](2);
        nodes[0].action = d.action;
        nodes[0].children = new uint32[](1);
        nodes[0].children[0] = 1;
        nodes[1].action = keep;
        d.plugin = CapitalTreePlugin(
            ProxyLib.deployMinimalProxy(
                address(new CapitalTreePlugin()), abi.encodeCall(CapitalTreePlugin.initialize, (d.dao, d.budget, nodes))
            )
        );
        d.dao.grant(address(d.dao), address(d.plugin), d.dao.EXECUTE_PERMISSION_ID());
        d.dao.grant(address(d.plugin), address(d.dao), CONFIGURE_PERMISSION_ID);
        d.dao.grant(address(d.plugin), ADMIN, PAUSE_PERMISSION_ID);
        d.dao.grant(address(d.budget), ADMIN, SET_RATE_PERMISSION_ID);
        d.dao.grant(address(d.budget), ADMIN, SET_BUDGET_PERMISSION_ID);
        d.dao.grant(address(d.action), ADMIN, SET_FILL_PERMISSION_ID);
        d.dao.grant(address(d.budget), ADMIN, SYNC_PERMISSION_ID);
        d.dao.grant(address(d.budget), address(d.dao), CHECKPOINT_PERMISSION_ID);
        d.dao.grant(address(d.budget), address(d.dao), SYNC_PERMISSION_ID);
        d.dao.grant(address(d.budget), address(d.action), CHECKPOINT_PERMISSION_ID);
        d.solver = new GenericFillSolver(operator, d.plugin);
        d.dao.grant(address(d.plugin), address(d.solver), TRIGGER_PERMISSION_ID);
        vm.stopPrank();

        vm.prank(address(d.dao));
        d.budget.writeCheckpoint(); // a stream starts at its first checkpoint
    }
}
