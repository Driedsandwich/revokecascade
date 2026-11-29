// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {CascadeFixture, MockBilling, MockCallbackProxy, TestTransport} from "./CascadeFixture.sol";
import {DemoToken, IERC20} from "../src/DemoAsset.sol";
import {ManagedPermission} from "../src/ManagedPermission.sol";
import {ManagedAllowance} from "../src/ManagedAllowance.sol";
import {RoleVault} from "../src/RoleVault.sol";
import {Roster} from "../src/Roster.sol";

contract RevokeCascadeTest is CascadeFixture {
    uint256 private constant IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    function testOnlyLasnaRegistersBothExactSubscriptions() public view {
        assertFalse(lasna.isReactVm());
        assertTrue(reactVm.isReactVm());
        assertEq(serviceContract.subscriptionCount(address(lasna)), 2);
        assertEq(serviceContract.subscriptionCount(address(reactVm)), 0);
        for (uint256 i; i < 2; ++i) {
            (uint256 chain, address origin, uint256 topic0, uint256 t1, uint256 t2, uint256 t3) =
                serviceContract.filters(address(lasna), i);
            assertEq(chain, BASE);
            assertEq(origin, address(roster));
            assertEq(topic0, i == 0 ? reactVm.GRANTED_TOPIC() : reactVm.REVOKED_TOPIC());
            assertEq(t1, IGNORE);
            assertEq(t2, IGNORE);
            assertEq(t3, IGNORE);
        }
    }

    function testRosterGrantRecordsExactScopeAndMirrorUsesVmStorage() public {
        IReactive.LogRecord memory log = _grantLog(SUBJECT, 2);
        assertEq(log.topic_0, reactVm.GRANTED_TOPIC());
        assertEq(log.data, abi.encode(roster.scope(2)));
        Vm.Log[] memory logs = _react(log);
        assertEq(logs.length, 1);
        TestTransport.Callback memory callback = _callback(logs[0]);
        assertEq(callback.chainId, UNI);
        assertEq(callback.target, address(manager));
        assertEq(callback.payload, abi.encodeCall(ManagedPermission.grant, (address(0), SUBJECT)));
        (uint8 mask, uint64 attempt) = reactVm.mirror(SUBJECT);
        assertEq(mask, 2);
        assertEq(attempt, 0);
        (mask,) = lasna.mirror(SUBJECT);
        assertEq(mask, 0);
        (mask,,) = roster.entries(SUBJECT);
        assertEq(mask, 2);
    }

    function testDryRunDemo() public {
        _applyGrant(SUBJECT, 1);
        _applyGrant(SUBJECT, 2);
        assertEq(manager.allowanceOf(SUBJECT), 5 ether);

        vm.chainId(BASE);
        vm.prank(SUBJECT);
        vault.withdraw(SUBJECT, 1 ether);
        vm.chainId(UNI);
        vm.prank(SUBJECT);
        uniToken.transferFrom(address(manager), SUBJECT, 1 ether);
        assertEq(baseToken.balanceOf(SUBJECT), 1 ether);
        assertEq(uniToken.balanceOf(SUBJECT), 1 ether);
        console2.log("Both permissions worked before revocation");

        vm.warp(100);
        IReactive.LogRecord memory origin = _revokeLog(SUBJECT);
        assertEq(origin.topic_0, reactVm.REVOKED_TOPIC());
        assertEq(origin.topic_2, uint256(REASON));
        assertEq(origin.data, abi.encode(uint8(3), uint64(1)));
        console2.log("Base Sepolia Roster Revoked at model timestamp", block.timestamp);

        Vm.Log[] memory logs = _react(origin);
        assertEq(logs.length, 2);
        TestTransport.Callback memory base = _callback(logs[0]);
        TestTransport.Callback memory uni = _callback(logs[1]);
        assertEq(base.chainId, BASE);
        assertEq(base.target, address(vault));
        assertEq(uni.chainId, UNI);
        assertEq(uni.target, address(manager));
        assertEq(base.payload, abi.encodeCall(ManagedPermission.revoke, (address(0), SUBJECT, uint64(1))));
        assertEq(base.payload, uni.payload);

        vm.warp(103);
        _deliver(base);
        vm.warp(105);
        _deliver(uni);

        (ManagedPermission.State baseState, uint64 baseTime, uint64 baseAttempt) = vault.permissions(SUBJECT);
        (ManagedPermission.State uniState, uint64 uniTime, uint64 uniAttempt) = manager.permissions(SUBJECT);
        assertEq(uint256(baseState), uint256(ManagedPermission.State.Revoked));
        assertEq(uint256(uniState), uint256(ManagedPermission.State.Revoked));
        assertEq(baseAttempt, 1);
        assertEq(uniAttempt, 1);
        assertEq(baseTime, 103);
        assertEq(uniTime, 105);
        assertEq(manager.allowanceOf(SUBJECT), 0);
        console2.log("Base Sepolia revocation block timestamp (model)", baseTime);
        console2.log("Unichain Sepolia revocation block timestamp (model)", uniTime);
        console2.log("Absolute destination timestamp difference (model seconds)", uniTime - baseTime);
        _assertDenied(SUBJECT);
        console2.log("Both delegate operations reverted after callback delivery");
    }

    function testRevokeOnlyFansOutToSubjectScopesAndLeavesAnotherSubjectActive() public {
        _applyGrant(SUBJECT, 1);
        _applyGrant(OTHER, 2);
        Vm.Log[] memory logs = _react(_revokeLog(SUBJECT));
        assertEq(logs.length, 1);
        assertEq(_callback(logs[0]).target, address(vault));
        _deliver(_callback(logs[0]));
        vm.prank(OTHER);
        uniToken.transferFrom(address(manager), OTHER, 1 ether);
        assertEq(manager.allowanceOf(OTHER), 4 ether);
    }

    function testRevocationBeforeGrantRecordsTombstoneOnBothDestinations() public {
        Vm.Log[] memory alreadyQueued = _react(_grantLog(SUBJECT, 1));
        IReactive.LogRecord memory delayed = _grantLog(SUBJECT, 2);
        Vm.Log[] memory logs = _react(_revokeLog(SUBJECT));
        assertEq(logs.length, 2);
        _deliver(_callback(logs[0]));
        _deliver(_callback(logs[1]));
        _deliver(_callback(alreadyQueued[0]));
        assertEq(_react(delayed).length, 0);
        (uint8 mask, uint64 attempt) = reactVm.mirror(SUBJECT);
        assertEq(mask, 3);
        assertEq(attempt, 1);
        _assertDenied(SUBJECT);
    }

    function testTwoOriginRevocationsAndDuplicateDeliveryPreserveFirstRevokedAt() public {
        _applyGrant(SUBJECT, 1);
        _applyGrant(SUBJECT, 2);
        IReactive.LogRecord memory first = _revokeLog(SUBJECT);
        Vm.Log[] memory firstCallbacks = _react(first);
        vm.warp(20);
        _deliver(_callback(firstCallbacks[0]));
        _deliver(_callback(firstCallbacks[1]));
        assertEq(_react(first).length, 0);

        IReactive.LogRecord memory second = _revokeLog(SUBJECT);
        Vm.Log[] memory next = _react(second);
        assertEq(next.length, 2);
        vm.warp(40);
        _deliver(_callback(next[0]));
        _deliver(_callback(next[1]));

        vm.recordLogs();
        _deliver(_callback(firstCallbacks[0]));
        _deliver(_callback(next[1]));
        assertEq(vm.getRecordedLogs().length, 0);
        (, uint64 baseTime, uint64 baseAttempt) = vault.permissions(SUBJECT);
        (, uint64 uniTime, uint64 uniAttempt) = manager.permissions(SUBJECT);
        assertEq(baseTime, 20);
        assertEq(uniTime, 20);
        assertEq(baseAttempt, 2);
        assertEq(uniAttempt, 2);
        assertEq(_react(first).length, 0);
        _assertDenied(SUBJECT);
    }

    function testRepeatGrantRetriesMissingDeliveryWithoutRefillingAllowance() public {
        _grantLog(SUBJECT, 2); // Drop the initial subscription delivery.
        _applyGrant(SUBJECT, 2);
        vm.prank(SUBJECT);
        uniToken.transferFrom(address(manager), SUBJECT, 2 ether);
        _applyGrant(SUBJECT, 2);
        assertEq(manager.allowanceOf(SUBJECT), 3 ether);
    }

    function testRosterRejectsNonOwnerForBothActions() public {
        vm.expectRevert(Roster.OwnerOnly.selector);
        vm.prank(OTHER);
        roster.grant(SUBJECT, 1);
        vm.expectRevert(Roster.OwnerOnly.selector);
        vm.prank(OTHER);
        roster.revoke(SUBJECT, REASON);
    }

    function testRosterRejectsInvalidInputsAndCannotRegrantRevokedAddress() public {
        vm.expectRevert(Roster.AddressRequired.selector);
        roster.grant(address(0), 1);
        vm.expectRevert(abi.encodeWithSelector(Roster.UnknownScope.selector, 3));
        roster.grant(SUBJECT, 3);
        vm.expectRevert(abi.encodeWithSelector(Roster.NoGrants.selector, SUBJECT));
        roster.revoke(SUBJECT, REASON);
        roster.grant(SUBJECT, 1);
        vm.expectRevert(Roster.ReasonRequired.selector);
        roster.revoke(SUBJECT, bytes32(0));
        roster.revoke(SUBJECT, REASON);
        vm.expectRevert(abi.encodeWithSelector(Roster.SubjectRevoked.selector, SUBJECT));
        roster.grant(SUBJECT, 2);
    }

    function testReactOnlyRunsInReactVm() public {
        IReactive.LogRecord memory log = _grantLog(SUBJECT, 1);
        vm.expectRevert(bytes("VM only"));
        lasna.react(log);
    }

    function testReactIgnoresForeignLogsAndMalformedGrant() public {
        IReactive.LogRecord memory log = _grantLog(SUBJECT, 1);
        log.chain_id = UNI;
        assertEq(_react(log).length, 0);
        log.chain_id = BASE;
        log._contract = OTHER;
        assertEq(_react(log).length, 0);
        log._contract = address(roster);
        log.topic_0 = 42;
        assertEq(_react(log).length, 0);
        log.topic_0 = reactVm.GRANTED_TOPIC();
        log.data = abi.encode(UNI, address(vault), keccak256("VAULT_OPERATOR"));
        assertEq(_react(log).length, 0);
        log.data = abi.encode(roster.scope(1));
        log.topic_1 += uint256(1) << 160;
        assertEq(_react(log).length, 0);
        log.topic_1 = 0;
        assertEq(_react(log).length, 0);
        (uint8 mask,) = reactVm.mirror(SUBJECT);
        assertEq(mask, 0);
    }

    function testReactIgnoresInvalidRevocationPayloads() public {
        _grantLog(SUBJECT, 1);
        IReactive.LogRecord memory log = _revokeLog(SUBJECT);
        log.data = hex"00";
        assertEq(_react(log).length, 0);
        log.data = abi.encode(4, 1);
        assertEq(_react(log).length, 0);
        log.data = abi.encode(0, 1);
        assertEq(_react(log).length, 0);
        log.data = abi.encode(1, 0);
        assertEq(_react(log).length, 0);
        log.data = abi.encode(1, uint256(type(uint64).max) + 1);
        assertEq(_react(log).length, 0);
        log.data = abi.encode(1, 1);
        log.topic_2 = 0;
        assertEq(_react(log).length, 0);
        (, uint64 attempt) = reactVm.mirror(SUBJECT);
        assertEq(attempt, 0);
    }

    function testDestinationsRequireProxyAndRvmIdForGrantAndRevoke() public {
        ManagedPermission[2] memory apps = [ManagedPermission(vault), ManagedPermission(manager)];
        address[2] memory proxies = [BASE_PROXY, UNI_PROXY];
        for (uint256 i; i < apps.length; ++i) {
            vm.expectRevert(bytes("Authorized sender only"));
            apps[i].grant(RVM_ID, SUBJECT);
            vm.expectRevert(bytes("Authorized sender only"));
            apps[i].revoke(RVM_ID, SUBJECT, 1);
            vm.expectRevert(bytes("Authorized RVM ID only"));
            vm.prank(proxies[i]);
            apps[i].grant(OTHER, SUBJECT);
            vm.expectRevert(bytes("Authorized RVM ID only"));
            vm.prank(proxies[i]);
            apps[i].revoke(OTHER, SUBJECT, 1);
        }
    }

    function testPayerRejectsUnauthorizedGasReimbursement() public {
        vm.expectRevert(bytes("Authorized sender only"));
        vault.pay(1);
        vm.expectRevert(bytes("Authorized sender only"));
        manager.pay(1);
        vm.expectRevert(bytes("Authorized sender only"));
        lasna.pay(1);
    }

    function testReactiveDebtStopsDispatchUntilInheritedCoverDebt() public {
        _applyGrant(SUBJECT, 1);
        IReactive.LogRecord memory source = _revokeLog(SUBJECT);
        serviceContract.setDebt(address(lasna), 3 wei);
        vm.deal(address(lasna), 2 wei);
        vm.expectRevert(bytes("Insufficient funds"));
        lasna.coverDebt();
        vm.expectRevert(abi.encodeWithSelector(MockBilling.OutstandingDebt.selector, address(lasna)));
        serviceContract.dispatch(address(lasna), reactVm, source);
        vm.deal(address(lasna), 5 wei);
        lasna.coverDebt();
        assertEq(serviceContract.debt(address(lasna)), 0);
        assertEq(address(lasna).balance, 2 wei);
        assertEq(_react(source).length, 1);
    }

    function testCallbackDebtBlocksOnlyIndebtedDestinationAndOriginRetryRecovers() public {
        _applyGrant(SUBJECT, 1);
        _applyGrant(SUBJECT, 2);
        Vm.Log[] memory logs = _react(_revokeLog(SUBJECT));
        _deliver(_callback(logs[0]));

        MockCallbackProxy proxy = MockCallbackProxy(payable(UNI_PROXY));
        proxy.setDebt(address(manager), 2 wei);
        TestTransport.Callback memory blocked = _callback(logs[1]);
        vm.expectRevert(abi.encodeWithSelector(MockBilling.OutstandingDebt.selector, address(manager)));
        proxy.deliver(blocked.target, blocked.gasLimit, blocked.payload, RVM_ID);
        assertEq(manager.allowanceOf(SUBJECT), 5 ether);
        vm.chainId(BASE);
        vm.prank(SUBJECT);
        vm.expectRevert(RoleVault.OperatorOnly.selector);
        vault.withdraw(OTHER, 1 ether);

        vm.deal(address(manager), 3 wei);
        manager.coverDebt();
        assertEq(proxy.debt(address(manager)), 0);
        assertEq(address(manager).balance, 1 wei);
        logs = _react(_revokeLog(SUBJECT));
        _deliver(_callback(logs[0]));
        _deliver(_callback(logs[1]));
        _assertDenied(SUBJECT);
    }

    function testCallbackGasAfterProxyOverheadControlsDeliveryAndPayment() public {
        Vm.Log[] memory logs = _react(_grantLog(SUBJECT, 2));
        TestTransport.Callback memory callback = _callback(logs[0]);
        MockCallbackProxy proxy = MockCallbackProxy(payable(UNI_PROXY));
        vm.txGasPrice(1 wei);
        vm.deal(address(manager), 1 ether);
        uint256 proxyBalance = address(proxy).balance;

        proxy.setOverhead(callback.gasLimit - 2_000);
        vm.expectRevert(bytes(""));
        proxy.deliver(callback.target, callback.gasLimit, callback.payload, RVM_ID);
        assertEq(manager.allowanceOf(SUBJECT), 0);
        assertEq(address(proxy).balance, proxyBalance);
        assertEq(address(manager).balance, 1 ether);

        proxy.setOverhead(callback.gasLimit - 100_000);
        _deliver(callback);
        assertEq(manager.allowanceOf(SUBJECT), 5 ether);
        uint256 payment = address(proxy).balance - proxyBalance;
        assertGt(payment, 0);
        assertLt(payment, 100_000);
        assertEq(address(manager).balance, 1 ether - payment);
    }

    function testTokenApprovalFailureRollsBackCallbackAndCanBeRetried() public {
        _applyGrant(SUBJECT, 2);
        Vm.Log[] memory logs = _react(_revokeLog(SUBJECT));
        TestTransport.Callback memory callback = _callback(logs[0]);
        vm.mockCall(address(uniToken), abi.encodeCall(IERC20.approve, (SUBJECT, 0)), abi.encode(false));
        vm.expectRevert(ManagedAllowance.ApprovalFailed.selector);
        MockCallbackProxy(payable(UNI_PROXY)).deliver(callback.target, callback.gasLimit, callback.payload, RVM_ID);
        (ManagedPermission.State state,, uint64 attempt) = manager.permissions(SUBJECT);
        assertEq(uint256(state), uint256(ManagedPermission.State.Granted));
        assertEq(attempt, 0);
        assertEq(manager.allowanceOf(SUBJECT), 5 ether);
        vm.clearMockedCalls();
        _deliver(callback);
        assertEq(manager.allowanceOf(SUBJECT), 0);
    }

    function testFuzzGrantedScopesFanOutExactly(uint8 mask, address subject) public {
        vm.assume(subject != address(0));
        mask = uint8(bound(mask, 1, 3));
        if ((mask & 1) != 0) _applyGrant(subject, 1);
        if ((mask & 2) != 0) _applyGrant(subject, 2);
        Vm.Log[] memory logs = _react(_revokeLog(subject));
        assertEq(logs.length, mask == 3 ? 2 : 1);
        assertEq(_callback(logs[0]).chainId, (mask & 1) != 0 ? BASE : UNI);
        if (mask == 3) assertEq(_callback(logs[1]).chainId, UNI);
        for (uint256 i; i < logs.length; ++i) _deliver(_callback(logs[i]));
        _assertDenied(subject);
    }

    function _assertDenied(address subject) private {
        vm.chainId(BASE);
        vm.expectRevert(RoleVault.OperatorOnly.selector);
        vm.prank(subject);
        vault.withdraw(OTHER, 1 ether);
        vm.chainId(UNI);
        vm.expectRevert(DemoToken.InsufficientAllowance.selector);
        vm.prank(subject);
        uniToken.transferFrom(address(manager), OTHER, 1 ether);
    }
}
