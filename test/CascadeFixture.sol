// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IPayer} from "reactive-lib/interfaces/IPayer.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {CascadeReactive} from "../src/CascadeReactive.sol";
import {DemoToken} from "../src/DemoAsset.sol";
import {ManagedAllowance} from "../src/ManagedAllowance.sol";
import {RoleVault} from "../src/RoleVault.sol";
import {Roster} from "../src/Roster.sol";

abstract contract MockBilling {
    error OutstandingDebt(address payer);

    mapping(address payer => uint256 amount) public debt;

    receive() external payable {
        uint256 due = debt[msg.sender];
        if (due != 0) {
            require(msg.value <= due, "payment exceeds debt");
            debt[msg.sender] = due - msg.value;
        }
    }

    function setDebt(address payer, uint256 amount) external {
        debt[payer] = amount;
    }

    function _requirePaid(address payer) internal view {
        if (debt[payer] != 0) revert OutstandingDebt(payer);
    }
}

contract MockService is MockBilling {
    struct Filter {
        uint256 chainId;
        address emitter;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
    }

    mapping(address subscriber => Filter[]) public filters;

    function subscriptionCount(address subscriber) external view returns (uint256) {
        return filters[subscriber].length;
    }

    function subscribe(uint256 chainId, address origin, uint256 topic0, uint256 topic1, uint256 topic2, uint256 topic3)
        external
    {
        filters[msg.sender].push(Filter(chainId, origin, topic0, topic1, topic2, topic3));
    }

    function dispatch(address subscriber, IReactive reactiveVm, IReactive.LogRecord calldata log) external {
        _requirePaid(subscriber);
        reactiveVm.react(log);
    }
}

contract MockCallbackProxy is MockBilling {
    error InsufficientCallbackGas(uint64 gasLimit, uint64 overhead);

    uint64 public overhead;

    function setOverhead(uint64 amount) external {
        overhead = amount;
    }

    function deliver(address target, uint64 gasLimit, bytes memory payload, address rvmId) external {
        _requirePaid(target);
        uint64 reserved = overhead;
        if (reserved >= gasLimit) revert InsufficientCallbackGas(gasLimit, reserved);
        require(payload.length >= 36, "callback requires identity argument");
        assembly ("memory-safe") {
            mstore(add(payload, 36), rvmId)
        }
        uint256 beforeCall = gasleft();
        (bool ok, bytes memory result) = target.call{gas: gasLimit - reserved}(payload);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(result, 32), mload(result))
            }
        }
        IPayer(payable(target)).pay((beforeCall - gasleft()) * tx.gasprice);
    }
}

library TestTransport {
    bytes32 internal constant CALLBACK_TOPIC = keccak256("Callback(uint256,address,uint64,bytes)");

    struct Callback {
        uint256 chainId;
        address target;
        uint64 gasLimit;
        bytes payload;
    }

    function sourceRecord(Vm.Log memory entry) internal pure returns (IReactive.LogRecord memory log) {
        log.chain_id = 84532;
        log._contract = entry.emitter;
        log.topic_0 = uint256(entry.topics[0]);
        log.topic_1 = uint256(entry.topics[1]);
        if (entry.topics.length > 2) log.topic_2 = uint256(entry.topics[2]);
        log.data = entry.data;
    }

    function decodeCallback(Vm.Log memory entry, address reactiveVm) internal pure returns (Callback memory callback) {
        require(entry.emitter == reactiveVm && entry.topics[0] == CALLBACK_TOPIC, "expected VM Callback");
        callback.chainId = uint256(entry.topics[1]);
        callback.target = address(uint160(uint256(entry.topics[2])));
        callback.gasLimit = uint64(uint256(entry.topics[3]));
        callback.payload = abi.decode(entry.data, (bytes));
    }
}

abstract contract CascadeFixture is Test {
    uint256 internal constant BASE = 84532;
    uint256 internal constant UNI = 1301;
    uint256 internal constant LASNA = 5318007;
    address internal constant SERVICE = 0x0000000000000000000000000000000000fffFfF;
    address internal constant BASE_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address internal constant UNI_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal constant RVM_ID = address(0xA11CE);
    address internal constant SUBJECT = address(0xB0B);
    address internal constant OTHER = address(0xBABE);
    bytes32 internal constant REASON = "engagement ended";

    DemoToken internal baseToken;
    DemoToken internal uniToken;
    RoleVault internal vault;
    ManagedAllowance internal manager;
    Roster internal roster;
    CascadeReactive internal reactVm;
    CascadeReactive internal lasna;
    MockService internal serviceContract;

    function setUp() public virtual {
        vm.chainId(BASE);
        baseToken = new DemoToken(100 ether);
        vault = new RoleVault(BASE_PROXY, RVM_ID, baseToken);
        assertTrue(baseToken.transfer(address(vault), 100 ether));
        vm.chainId(UNI);
        uniToken = new DemoToken(100 ether);
        manager = new ManagedAllowance(UNI_PROXY, RVM_ID, uniToken, 5 ether);
        assertTrue(uniToken.transfer(address(manager), 100 ether));

        vm.chainId(BASE);
        roster = new Roster(address(vault), address(manager));
        vm.chainId(LASNA);
        reactVm = new CascadeReactive(address(roster), address(vault), address(manager));
        vm.etch(SERVICE, address(new MockService()).code);
        serviceContract = MockService(payable(SERVICE));
        lasna = new CascadeReactive(address(roster), address(vault), address(manager));
        bytes memory proxyCode = address(new MockCallbackProxy()).code;
        vm.etch(BASE_PROXY, proxyCode);
        vm.etch(UNI_PROXY, proxyCode);
        MockCallbackProxy(payable(BASE_PROXY)).setOverhead(50_000);
        MockCallbackProxy(payable(UNI_PROXY)).setOverhead(50_000);
        vm.deal(address(this), 10 ether);
        vm.chainId(BASE);
    }

    function _grantLog(address subject, uint8 scopeId) internal returns (IReactive.LogRecord memory) {
        vm.chainId(BASE);
        vm.recordLogs();
        roster.grant(subject, scopeId);
        return TestTransport.sourceRecord(vm.getRecordedLogs()[0]);
    }

    function _revokeLog(address subject) internal returns (IReactive.LogRecord memory) {
        vm.chainId(BASE);
        vm.recordLogs();
        roster.revoke(subject, REASON);
        return TestTransport.sourceRecord(vm.getRecordedLogs()[0]);
    }

    function _react(IReactive.LogRecord memory source) internal returns (Vm.Log[] memory) {
        vm.chainId(LASNA);
        vm.recordLogs();
        serviceContract.dispatch(address(lasna), reactVm, source);
        return vm.getRecordedLogs();
    }

    function _deliver(TestTransport.Callback memory callback) internal {
        assertEq(callback.gasLimit, reactVm.CALLBACK_GAS());
        vm.chainId(callback.chainId);
        address proxy = callback.chainId == BASE ? BASE_PROXY : UNI_PROXY;
        MockCallbackProxy(payable(proxy)).deliver(callback.target, callback.gasLimit, callback.payload, RVM_ID);
    }

    function _applyGrant(address subject, uint8 scopeId) internal {
        Vm.Log[] memory logs = _react(_grantLog(subject, scopeId));
        assertEq(logs.length, 1);
        _deliver(_callback(logs[0]));
    }

    function _callback(Vm.Log memory entry) internal view returns (TestTransport.Callback memory) {
        return TestTransport.decodeCallback(entry, address(reactVm));
    }
}
