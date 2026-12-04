// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IDAO} from "@aragon/osx-commons-contracts/src/dao/IDAO.sol";
import {Action} from "@aragon/osx-commons-contracts/src/executors/IExecutor.sol";
import {INodeAction} from "../interfaces/INodeAction.sol";
import {IBudget, ICheckpointedBudget} from "../interfaces/IBudget.sol";
import {IFiller} from "../interfaces/IFiller.sol";
import {IComponent} from "../interfaces/IComponent.sol";
import {BaseAction} from "./base/BaseAction.sol";
import {Asset} from "../lib/types.sol";
import {SET_SETTINGS_PERMISSION_ID, CHECKPOINT_PERMISSION_ID} from "../lib/constants.sol";

/// @title OpenFillAction
/// @notice Take-it-or-leave-it swap priced as a Dutch auction. It offers its whole input; the DAO
///         demands a flat `demandPerFill` back; any filler can take it.
/// @dev The price obtained is `demandPerFill / offered`, so it worsens as the offer grows. The
///      action has no cap of its own: the recipe sets the worst price through the cap of the
///      stream that feeds it (`StreamBudget.maxBudget`) and the nodes above it. The worst
///      price is `demandPerFill` over the most the node can receive.
///      Changing `demandPerFill` restarts the budget, so a filler cannot take an offer that
///      accumulated under the old demand at the new one.
///      `demandPerFill` is a minimum. On a node marked `forwardSurplus`, the children get everything
///      the filler sent; otherwise they get `demandPerFill` and the rest stays in the DAO.
contract OpenFillAction is BaseAction {
    /// @inheritdoc INodeAction
    /// @dev The budget restarted when `demandPerFill` changes
    IBudget public override budget;

    /// @notice The token the DAO must receive back
    IERC20 public demandedToken;

    /// @notice How much of the demanded token must come back per fill
    uint256 public demandPerFill;

    /// @notice Emitted when the demand is set or updated
    event DemandPerFillUpdated(uint256 demandPerFill);

    /// @notice Thrown when the budget is address(0)
    error NoBudget();

    /// @notice Thrown when the demanded token is not a contract
    error InvalidToken();

    /// @notice Thrown when the demanded token is the budget's token
    error SameToken();

    /// @notice Thrown when the demand is zero (it would give the offered token away)
    error ZeroDemand();

    /// @notice Thrown when the DAO holds less of the demanded token than the fill requires
    error DemandNotMet(uint256 required, uint256 actual);

    /// @notice Thrown when the DAO gave away more of the offered token than the offer
    error OfferExceeded(uint256 minBalance, uint256 actual);

    /// @notice Initializes the action, bound to the flow's budget
    /// @param _dao The DAO executing the fills
    /// @param _deps `[budget]`: the flow's `StreamBudget`, which this action restarts when the demand changes
    /// @param _settings `abi.encode(IERC20 demandedToken, uint256 demandPerFill)`: the ERC20 token the
    ///        DAO must receive back, and how much of it must come back per fill
    function initialize(IDAO _dao, address[] calldata _deps, bytes calldata _settings) external initializer {
        if (_deps.length != 1) revert WrongDependencyCount(1, _deps.length);
        ICheckpointedBudget _budget = ICheckpointedBudget(_deps[0]);
        (IERC20 _demandedToken, uint256 _demandPerFill) = abi.decode(_settings, (IERC20, uint256));
        if (address(_budget) == address(0)) revert NoBudget();
        if (address(_demandedToken).code.length == 0) revert InvalidToken();
        if (address(_demandedToken) == address(_budget.token())) revert SameToken();

        __DaoAuthorizableUpgradeable_init(_dao);

        budget = _budget;
        demandedToken = _demandedToken;
        _setDemandPerFill(_demandPerFill);
    }

    // INodeAction

    /// @inheritdoc INodeAction
    /// @dev Nothing blocks a fill. Snapshot: the DAO's balances of the offered and the demanded
    ///      token before it.
    function preconditions(address, bytes calldata, Asset calldata _input, Asset calldata _output)
        external
        view
        virtual
        override
        returns (bytes memory)
    {
        address _dao = address(dao());
        return abi.encode(_input.token.balanceOf(_dao), _output.token.balanceOf(_dao));
    }

    /// @inheritdoc INodeAction
    /// @dev ERC20 offer of the whole input: approve it to the caller, call it back, clear the approval.
    function build(address _caller, bytes calldata _data, Asset calldata _input)
        external
        view
        virtual
        returns (Asset memory _output, Action[] memory _actions)
    {
        _output = Asset({token: demandedToken, amount: demandPerFill});

        bytes memory _callback =
            abi.encodeCall(IFiller.fillOffer, (_input.token, _input.amount, demandedToken, demandPerFill, _data));

        address _in = address(_input.token);
        _actions = new Action[](3);
        _actions[0] = Action({to: _in, value: 0, data: abi.encodeCall(IERC20.approve, (_caller, _input.amount))});
        _actions[1] = Action({to: _caller, value: 0, data: _callback});
        _actions[2] = Action({to: _in, value: 0, data: abi.encodeCall(IERC20.approve, (_caller, 0))});
    }

    /// @inheritdoc INodeAction
    /// @dev Reverts the whole trigger unless the DAO gave at most the input and received at least
    ///      the output. The two tokens differ (`SameToken`), so each balance moves on its own.
    function postconditions(address, Asset calldata _input, Asset calldata _output, bytes calldata _snapshot)
        external
        view
        virtual
        override
    {
        (uint256 _inBefore, uint256 _outBefore) = abi.decode(_snapshot, (uint256, uint256));
        address _dao = address(dao());

        uint256 _inBalance = _input.token.balanceOf(_dao);
        if (_inBefore > _input.amount && _inBalance < _inBefore - _input.amount) {
            revert OfferExceeded(_inBefore - _input.amount, _inBalance);
        }

        uint256 _minOutBalance = _outBefore + _output.amount;
        uint256 _outBalance = _output.token.balanceOf(_dao);
        if (_outBalance < _minOutBalance) revert DemandNotMet(_minOutBalance, _outBalance);
    }

    // Manager settings

    /// @notice Updates how much must come back per fill, and restarts the budget from zero if it has started
    /// @dev Restarts the whole budget, not just this node's share of it. The action needs
    ///      CHECKPOINT_PERMISSION_ID on its budget.
    function setDemandPerFill(uint256 _demandPerFill) external virtual auth(SET_SETTINGS_PERMISSION_ID) {
        _setDemandPerFill(_demandPerFill);
        _restartAuction();
    }

    /// @inheritdoc IComponent
    /// @dev Changing the demand restarts the budget with a checkpoint
    function requiredPermissions(address, address, address _budget)
        external
        view
        virtual
        override
        returns (Permission[] memory _permissions)
    {
        _permissions = new Permission[](1);
        _permissions[0] = Permission(_budget, address(this), CHECKPOINT_PERMISSION_ID);
    }

    // Internal

    /// @dev The budget is an `ICheckpointedBudget`: OpenFill is built for a `StreamBudget`.
    ///      An unstarted budget has nothing to restart, and a checkpoint would start it.
    function _restartAuction() internal virtual {
        ICheckpointedBudget _budget = ICheckpointedBudget(address(budget));
        if (_budget.started()) _budget.writeCheckpoint();
    }

    function _setDemandPerFill(uint256 _demandPerFill) internal virtual {
        if (_demandPerFill == 0) revert ZeroDemand();
        demandPerFill = _demandPerFill;
        emit DemandPerFillUpdated(_demandPerFill);
    }
}
