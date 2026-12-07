// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {DAO} from "@aragon/osx/core/dao/DAO.sol";
import {IDAO} from "@aragon/osx-commons-contracts/src/dao/IDAO.sol";
import {ProxyLib} from "@aragon/osx-commons-contracts/src/utils/deployment/ProxyLib.sol";
import {StreamBudget} from "../../src/budgets/StreamBudget.sol";
import {BalanceBudget} from "../../src/budgets/BalanceBudget.sol";
import {MerkleClaimBudget} from "../../src/budgets/MerkleClaimBudget.sol";
import {OpenFillAction} from "../../src/actions/OpenFillAction.sol";
import {TransferAction} from "../../src/actions/TransferAction.sol";
import {TransferToBeneficiaryAction} from "../../src/actions/TransferToBeneficiaryAction.sol";
import {BurnAction} from "../../src/actions/BurnAction.sol";
import {KeepAction} from "../../src/actions/KeepAction.sol";
import {WeightSplitter} from "../../src/splitters/WeightSplitter.sol";
import {CapitalTreePlugin} from "../../src/CapitalTreePlugin.sol";
import {IBudget} from "../../src/interfaces/IBudget.sol";
import {INodeAction} from "../../src/interfaces/INodeAction.sol";
import {Node} from "../../src/lib/types.sol";
import {
    PAUSE_PERMISSION_ID,
    SET_RATE_PERMISSION_ID,
    SET_FILL_PERMISSION_ID,
    SET_BUDGET_PERMISSION_ID,
    CHECKPOINT_PERMISSION_ID,
    SYNC_PERMISSION_ID,
    TRIGGER_PERMISSION_ID,
    CONFIGURE_PERMISSION_ID,
    RECORD_CLAIM_PERMISSION_ID
} from "../../src/lib/constants.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";

/// @dev Metadata links for the deploy script, one per component (see metadata/uris.json)
string constant METADATA_URIS = '{"release":"ipfs://release","build":"ipfs://build","components":{'
    '"StreamBudget":"ipfs://StreamBudget","BalanceBudget":"ipfs://BalanceBudget",'
    '"OpenFillAction":"ipfs://OpenFillAction","MerkleClaimBudget":"ipfs://MerkleClaimBudget",'
    '"TransferAction":"ipfs://TransferAction","TransferToBeneficiaryAction":"ipfs://TransferToBeneficiaryAction",'
    '"BurnAction":"ipfs://BurnAction","KeepAction":"ipfs://KeepAction","WeightSplitter":"ipfs://WeightSplitter","VaultDonateAction":"ipfs://VaultDonateAction"}}';

/// @notice A DAO holding the offered token A and some pre-existing demanded token B.
///         The test contract is the DAO's ROOT, so it can grant permissions directly.
abstract contract Fixture is Test {
    address internal constant BURN = 0x000000000000000000000000000000000000dEaD;
    address internal constant ANY_ADDR = address(type(uint160).max);
    INodeAction internal constant NO_ACTION = INodeAction(address(0));

    uint256 internal constant DAO_A = 100 ether; // offered token held by the DAO
    uint256 internal constant DAO_B = 500 ether; // pre-existing demanded token: must never be spent
    uint256 internal constant RATE = 10 ether; // offer growth per epoch
    uint256 internal constant EPOCH = 1 days;
    uint256 internal constant DEMAND = 1000 ether; // B demanded per fill
    uint256 internal constant STREAM_CAP = 20 ether; // 1,000 B for at most 20 A: 50 B per A or better

    address internal manager = makeAddr("manager");
    address internal guardian = makeAddr("guardian");
    address internal fee = makeAddr("fee");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    // Leaves without settings, cloned for the test DAO
    BurnAction internal burn;
    KeepAction internal keep;
    TransferToBeneficiaryAction internal toBeneficiary;

    DAO internal dao;
    ERC20Mock internal tokenA;
    ERC20Mock internal tokenB;
    bytes[] internal noData;

    function setUp() public virtual {
        vm.warp(1_000_000);

        dao = DAO(
            payable(ProxyLib.deployUUPSProxy(
                    address(new DAO()), abi.encodeCall(DAO.initialize, ("", address(this), address(0), ""))
                ))
        );

        tokenA = new ERC20Mock("Offered", "A");
        tokenB = new ERC20Mock("Demanded", "B");
        tokenA.mint(address(dao), DAO_A);
        tokenB.mint(address(dao), DAO_B);

        burn = BurnAction(
            ProxyLib.deployMinimalProxy(
                address(new BurnAction()), abi.encodeCall(BurnAction.initialize, (dao, _noDeps(), ""))
            )
        );
        keep = _deployKeep(dao);
        toBeneficiary = TransferToBeneficiaryAction(
            ProxyLib.deployMinimalProxy(
                address(new TransferToBeneficiaryAction()),
                abi.encodeCall(TransferToBeneficiaryAction.initialize, (dao, _noDeps(), ""))
            )
        );
    }

    // Budgets

    /// @dev A stream of token A, started. Deploy after funding the DAO: the budget records the balance it sees at the start.
    function _deployBudget(uint256 _rate, uint256 _maxBudget) internal returns (StreamBudget) {
        return _deployStream(tokenA, _rate, _maxBudget);
    }

    /// @dev A stream of any ERC20 token
    function _deployStream(IERC20 _token, uint256 _rate, uint256 _maxBudget) internal returns (StreamBudget _budget) {
        _budget = StreamBudget(
            ProxyLib.deployMinimalProxy(
                address(new StreamBudget()),
                abi.encodeCall(StreamBudget.initialize, (dao, _noDeps(), abi.encode(_token, _rate, _maxBudget, EPOCH)))
            )
        );
        dao.grant(address(_budget), manager, SET_RATE_PERMISSION_ID);
        dao.grant(address(_budget), manager, SET_BUDGET_PERMISSION_ID);
        dao.grant(address(_budget), manager, SYNC_PERMISSION_ID);
        dao.grant(address(_budget), address(dao), CHECKPOINT_PERMISSION_ID);
        dao.grant(address(_budget), address(dao), SYNC_PERMISSION_ID);
        vm.prank(address(dao));
        _budget.writeCheckpoint(); // a stream starts at its first checkpoint
    }

    /// @dev What `_budget` gives a flow triggered without budget data
    function _available(IBudget _budget) internal view returns (uint256 _amount) {
        _amount = _budget.available(address(0), "");
    }

    function _deployBalanceBudget(IERC20 _token) internal returns (BalanceBudget _budget) {
        _budget = BalanceBudget(
            ProxyLib.deployMinimalProxy(
                address(new BalanceBudget()),
                abi.encodeCall(BalanceBudget.initialize, (dao, _noDeps(), abi.encode(_token)))
            )
        );
    }

    // Actions

    /// @dev Demands token B. Bound to `_budget`, which it restarts when its demand changes.
    function _deployAction(StreamBudget _budget) internal returns (OpenFillAction) {
        return _deployOpenFill(_budget, tokenB);
    }

    /// @dev Demands any ERC20 token
    function _deployOpenFill(StreamBudget _budget, IERC20 _demanded) internal returns (OpenFillAction _action) {
        _action = OpenFillAction(
            ProxyLib.deployMinimalProxy(
                address(new OpenFillAction()),
                abi.encodeCall(OpenFillAction.initialize, (dao, _deps(address(_budget)), abi.encode(_demanded, DEMAND)))
            )
        );
        dao.grant(address(_action), manager, SET_FILL_PERMISSION_ID);
        dao.grant(address(_budget), address(_action), CHECKPOINT_PERMISSION_ID);
    }

    function _deployMerkle(IERC20 _token, bytes32 _root) internal returns (MerkleClaimBudget _merkle) {
        _merkle = MerkleClaimBudget(
            ProxyLib.deployMinimalProxy(
                address(new MerkleClaimBudget()),
                abi.encodeCall(MerkleClaimBudget.initialize, (dao, _noDeps(), abi.encode(_token, _root)))
            )
        );
        dao.grant(address(_merkle), manager, SET_BUDGET_PERMISSION_ID);
        dao.grant(address(_merkle), address(dao), RECORD_CLAIM_PERMISSION_ID);
    }

    function _deployTransfer(address _to) internal returns (TransferAction) {
        return TransferAction(
            ProxyLib.deployMinimalProxy(
                address(new TransferAction()),
                abi.encodeCall(TransferAction.initialize, (dao, _noDeps(), abi.encode(_to)))
            )
        );
    }

    function _deployWeightSplitter(uint32[] memory _weights) internal returns (WeightSplitter) {
        return WeightSplitter(
            ProxyLib.deployMinimalProxy(
                address(new WeightSplitter()),
                abi.encodeCall(WeightSplitter.initialize, (dao, _noDeps(), abi.encode(_weights)))
            )
        );
    }

    /// @dev A keep leaf bound to `_dao` (another DAO's component when `_dao` isn't the test DAO)
    function _deployKeep(IDAO _dao) internal returns (KeepAction) {
        return KeepAction(
            ProxyLib.deployMinimalProxy(
                address(new KeepAction()), abi.encodeCall(KeepAction.initialize, (_dao, _noDeps(), ""))
            )
        );
    }

    /// @dev A component's dependencies when it has none
    function _noDeps() internal pure returns (address[] memory) {
        return new address[](0);
    }

    /// @dev A component's single dependency
    function _deps(address _dependency) internal pure returns (address[] memory _addresses) {
        _addresses = new address[](1);
        _addresses[0] = _dependency;
    }

    // Plugin

    /// @dev Same grants as CapitalTreePluginSetup: anyone triggers, the DAO configures, the manager pauses
    function _deployPlugin(IBudget _budget, Node[] memory _tree) internal returns (CapitalTreePlugin _plugin) {
        _plugin = CapitalTreePlugin(
            ProxyLib.deployMinimalProxy(
                address(new CapitalTreePlugin()), abi.encodeCall(CapitalTreePlugin.initialize, (dao, _budget, _tree))
            )
        );
        dao.grant(address(dao), address(_plugin), dao.EXECUTE_PERMISSION_ID());
        dao.grant(address(_plugin), ANY_ADDR, TRIGGER_PERMISSION_ID);
        dao.grant(address(_plugin), address(dao), CONFIGURE_PERMISSION_ID);
        dao.grant(address(_plugin), manager, PAUSE_PERMISSION_ID);
    }

    // Trees

    /// @dev A single node with no children
    function _leaf(INodeAction _action) internal pure returns (Node memory _node) {
        _node.action = _action;
    }

    /// @dev A node with one child
    function _then(INodeAction _action, uint32 _child) internal pure returns (Node memory _node) {
        _node.action = _action;
        _node.children = new uint32[](1);
        _node.children[0] = _child;
    }

    /// @dev A node with two children, split by a weight splitter (fractions of RATIO_BASE)
    function _branch(INodeAction _action, uint32 _childA, uint32 _weightA, uint32 _childB, uint32 _weightB)
        internal
        returns (Node memory _node)
    {
        _node.action = _action;
        _node.children = new uint32[](2);
        (_node.children[0], _node.children[1]) = (_childA, _childB);
        uint32[] memory _weights = new uint32[](2);
        (_weights[0], _weights[1]) = (_weightA, _weightB);
        _node.splitter = _deployWeightSplitter(_weights);
    }

    /// @dev A one-node tree
    function _one(INodeAction _action) internal pure returns (Node[] memory _tree) {
        _tree = new Node[](1);
        _tree[0] = _leaf(_action);
    }

    /// @dev `_a` → `_b`
    function _chain(INodeAction _a, INodeAction _b) internal pure returns (Node[] memory _tree) {
        _tree = new Node[](2);
        (_tree[0], _tree[1]) = (_then(_a, 1), _leaf(_b));
    }

    /// @dev `_a` → `_b` → `_c`
    function _chain(INodeAction _a, INodeAction _b, INodeAction _c) internal pure returns (Node[] memory _tree) {
        _tree = new Node[](3);
        (_tree[0], _tree[1], _tree[2]) = (_then(_a, 1), _then(_b, 2), _leaf(_c));
    }

    /// @dev `_root` paying 95% to the burn address and 5% to the fee address
    function _splitToBurnAndFee(INodeAction _root) internal returns (Node[] memory) {
        return _fork(_root, 950_000, _deployTransfer(BURN), 50_000, _deployTransfer(fee));
    }

    /// @dev `_root` split by weight between two leaves
    function _fork(INodeAction _root, uint32 _weightA, INodeAction _a, uint32 _weightB, INodeAction _b)
        internal
        returns (Node[] memory _tree)
    {
        _tree = new Node[](3);
        (_tree[0], _tree[1], _tree[2]) = (_branch(_root, 1, _weightA, 2, _weightB), _leaf(_a), _leaf(_b));
    }
}
