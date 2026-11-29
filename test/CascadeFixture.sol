// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IPayer} from "@reactive/src/interfaces/IPayer.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {CascadeReactive} from "../src/CascadeReactive.sol";
import {DemoToken} from "../src/DemoAsset.sol";
import {ManagedAllowance} from "../src/ManagedAllowance.sol";
import {RoleVault} from "../src/RoleVault.sol";
import {Roster} from "../src/Roster.sol";

abstract contract MockBilling {
    error OutstandingDebt(address payer);

    mapping(address payer => uint256 amount) public debt;
    mapping(address payer => uint256 amount) public reserves;

    receive() external payable {
        _settle(msg.sender, msg.value);
    }

    function depositTo(address payer) external payable {
        reserves[payer] += _settle(payer, msg.value);
    }

    function setDebt(address payer, uint256 amount) external {
        debt[payer] = amount;
    }

    function _settle(address payer, uint256 amount) private returns (uint256 remainder) {
        uint256 due = debt[payer];
        uint256 paid = amount < due ? amount : due;
        if (paid != 0) debt[payer] = due - paid;
        return amount - paid;
    }

    function _requirePaid(address payer) internal view {
        if (debt[payer] != 0) revert OutstandingDebt(payer);
    }
}

contract MockSystem is MockBilling {
    struct Filter {
        uint256 chainId;
        address emitter;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
    }

    mapping(address subscriber => Filter[]) public filters;
    mapping(address sender => ISystemContract.CallbackConfiguration_V_1_0[]) private requests;

    function subscriptionCount(address subscriber) external view returns (uint256) {
        return filters[subscriber].length;
    }

    function subscribe(uint256 chainId, address origin, uint256 topic0, uint256 topic1, uint256 topic2, uint256 topic3)
        external
    {
        filters[msg.sender].push(Filter(chainId, origin, topic0, topic1, topic2, topic3));
    }

    function unsubscribe(
        uint256 chainId,
        address origin,
        uint256 topic0,
        uint256 topic1,
        uint256 topic2,
        uint256 topic3
    ) external {
        Filter[] storage active = filters[msg.sender];
        for (uint256 i; i < active.length; ++i) {
            Filter storage filter = active[i];
            if (
                filter.chainId == chainId && filter.emitter == origin && filter.topic0 == topic0
                    && filter.topic1 == topic1 && filter.topic2 == topic2 && filter.topic3 == topic3
            ) {
                active[i] = active[active.length - 1];
                active.pop();
                return;
            }
        }
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 calldata config) external {
        requests[msg.sender].push(config);
    }

    function requestCount(address sender) external view returns (uint256) {
        return requests[sender].length;
    }

    function requestsSince(address sender, uint256 start)
        external
        view
        returns (ISystemContract.CallbackConfiguration_V_1_0[] memory result)
    {
        ISystemContract.CallbackConfiguration_V_1_0[] storage recorded = requests[sender];
        result = new ISystemContract.CallbackConfiguration_V_1_0[](recorded.length - start);
        for (uint256 i; i < result.length; ++i) {
            result[i] = recorded[start + i];
        }
    }

    function dispatch(IReactive reactive, IReactive.LogRecord calldata log) external {
        _requirePaid(address(reactive));
        reactive.react(log);
    }
}

contract MockCallbackProxy is MockBilling {
    error InsufficientCallbackGas(uint64 gasLimit, uint64 overhead);

    uint64 public overhead;

    function setOverhead(uint64 amount) external {
        overhead = amount;
    }

    function deliver(address target, uint64 gasLimit, bytes memory payload, address reactiveSender) external {
        _requirePaid(target);
        uint64 reserved = overhead;
        if (reserved >= gasLimit) revert InsufficientCallbackGas(gasLimit, reserved);
        require(payload.length >= 36, "callback requires identity argument");
        assembly ("memory-safe") {
            mstore(add(payload, 36), reactiveSender)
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
    function sourceRecord(Vm.Log memory entry) internal view returns (IReactive.LogRecord memory log) {
        log.chainId = block.chainid;
        log.contractAddress = entry.emitter;
        log.opCode = entry.topics.length;
        log.topic0 = uint256(entry.topics[0]);
        log.topic1 = uint256(entry.topics[1]);
        if (entry.topics.length > 2) log.topic2 = uint256(entry.topics[2]);
        if (entry.topics.length > 3) log.topic3 = uint256(entry.topics[3]);
        log.data = entry.data;
        log.blockNumber = block.number;
    }
}

abstract contract CascadeFixture is Test {
    uint256 internal constant BASE = 84532;
    uint256 internal constant UNI = 1301;
    uint256 internal constant LASNA = 5318007;
    address internal constant SYSTEM_ADDRESS = 0x8888888888888888888888888888888888888888;
    address internal constant BASE_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address internal constant UNI_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address internal constant SUBJECT = address(0xB0B);
    address internal constant OTHER = address(0xBABE);
    bytes32 internal constant REASON = "engagement ended";

    DemoToken internal baseToken;
    DemoToken internal uniToken;
    RoleVault internal vault;
    ManagedAllowance internal manager;
    Roster internal roster;
    CascadeReactive internal reactive;
    MockSystem internal system;

    function setUp() public virtual {
        vm.chainId(BASE);
        roster = new Roster();

        vm.chainId(LASNA);
        vm.etch(SYSTEM_ADDRESS, address(new MockSystem()).code);
        system = MockSystem(payable(SYSTEM_ADDRESS));
        reactive = new CascadeReactive(address(roster));

        bytes memory proxyCode = address(new MockCallbackProxy()).code;
        vm.etch(BASE_PROXY, proxyCode);
        vm.etch(UNI_PROXY, proxyCode);
        MockCallbackProxy(payable(BASE_PROXY)).setOverhead(50_000);
        MockCallbackProxy(payable(UNI_PROXY)).setOverhead(50_000);

        vm.chainId(BASE);
        baseToken = new DemoToken(100 ether);
        vault = new RoleVault(IPayable(payable(BASE_PROXY)), address(reactive), baseToken);
        assertTrue(baseToken.transfer(address(vault), 100 ether));
        vm.chainId(UNI);
        uniToken = new DemoToken(100 ether);
        manager = new ManagedAllowance(IPayable(payable(UNI_PROXY)), address(reactive), uniToken, 5 ether);
        assertTrue(uniToken.transfer(address(manager), 100 ether));

        vm.chainId(LASNA);
        reactive.setDestinations(address(vault), address(manager));
        vm.chainId(BASE);
        roster.setDestinations(address(vault), address(manager));
        vm.deal(address(this), 10 ether);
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

    function _react(IReactive.LogRecord memory source)
        internal
        returns (ISystemContract.CallbackConfiguration_V_1_0[] memory)
    {
        vm.chainId(LASNA);
        uint256 start = system.requestCount(address(reactive));
        system.dispatch(reactive, source);
        return system.requestsSince(address(reactive), start);
    }

    function _deliver(ISystemContract.CallbackConfiguration_V_1_0 memory callback) internal {
        assertEq(callback.gasLimit, reactive.CALLBACK_GAS());
        vm.chainId(callback.chainId);
        address proxy = callback.chainId == BASE ? BASE_PROXY : UNI_PROXY;
        MockCallbackProxy(payable(proxy))
            .deliver(callback.recipient, callback.gasLimit, callback.payload, address(reactive));
    }

    function _applyGrant(address subject, uint8 scopeId) internal {
        ISystemContract.CallbackConfiguration_V_1_0[] memory callbacks = _react(_grantLog(subject, scopeId));
        assertEq(callbacks.length, 1);
        _deliver(callbacks[0]);
    }
}
