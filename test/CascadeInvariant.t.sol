// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {CascadeFixture, MockCallbackProxy, TestTransport} from "./CascadeFixture.sol";
import {CascadeReactive} from "../src/CascadeReactive.sol";
import {ManagedPermission} from "../src/ManagedPermission.sol";
import {Roster} from "../src/Roster.sol";

contract CascadeHandler {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    Roster private immutable roster;
    CascadeReactive private immutable reactVm;
    address private immutable baseProxy;
    address private immutable uniProxy;
    address private immutable rvmId;

    mapping(address => mapping(uint8 => TestTransport.Callback)) private queuedGrants;
    mapping(address => mapping(uint8 => TestTransport.Callback)) private queuedRevokes;
    mapping(address => uint8) public revokesDelivered;

    constructor(Roster roster_, CascadeReactive reactVm_, address baseProxy_, address uniProxy_, address rvmId_) {
        roster = roster_;
        reactVm = reactVm_;
        baseProxy = baseProxy_;
        uniProxy = uniProxy_;
        rvmId = rvmId_;
    }

    function subject(uint256 seed) public pure returns (address) {
        return address(uint160(0xA000 + (seed % 4)));
    }

    function grant(uint256 seed, bool onBase) external {
        address who = subject(seed);
        (, uint64 attempt,) = roster.entries(who);
        if (attempt != 0) return;
        uint8 scope = onBase ? 1 : 2;
        VM.recordLogs();
        VM.prank(roster.owner());
        roster.grant(who, scope);
        Vm.Log memory log = VM.getRecordedLogs()[0];
        VM.recordLogs();
        reactVm.react(TestTransport.sourceRecord(log));
        queuedGrants[who][scope] = TestTransport.decodeCallback(VM.getRecordedLogs()[0], address(reactVm));
    }

    function revoke(uint256 seed) external {
        address who = subject(seed);
        (uint8 scopes,,) = roster.entries(who);
        if (scopes == 0) return;
        VM.recordLogs();
        VM.prank(roster.owner());
        roster.revoke(who, "invariant");
        Vm.Log memory log = VM.getRecordedLogs()[0];
        VM.recordLogs();
        reactVm.react(TestTransport.sourceRecord(log));
        Vm.Log[] memory callbacks = VM.getRecordedLogs();
        require(callbacks.length == (scopes == 3 ? 2 : 1), "missing callback");
        for (uint256 i; i < callbacks.length; ++i) {
            TestTransport.Callback memory callback = TestTransport.decodeCallback(callbacks[i], address(reactVm));
            uint8 scope = callback.chainId == 84532 ? 1 : 2;
            queuedRevokes[who][scope] = callback;
        }
    }

    function deliverGrant(uint256 seed, bool onBase) external {
        _deliver(queuedGrants[subject(seed)][onBase ? 1 : 2], onBase);
    }

    function deliverRevoke(uint256 seed, bool onBase) external {
        address who = subject(seed);
        uint8 scope = onBase ? 1 : 2;
        if (_deliver(queuedRevokes[who][scope], onBase)) revokesDelivered[who] |= scope;
    }

    function _deliver(TestTransport.Callback memory callback, bool onBase) private returns (bool) {
        if (callback.target == address(0)) return false;
        address proxy = onBase ? baseProxy : uniProxy;
        MockCallbackProxy(payable(proxy)).deliver(callback.target, callback.gasLimit, callback.payload, rvmId);
        return true;
    }
}

contract CascadeInvariantTest is CascadeFixture {
    CascadeHandler private handler;

    function setUp() public override {
        super.setUp();
        handler = new CascadeHandler(roster, reactVm, BASE_PROXY, UNI_PROXY, RVM_ID);
        targetContract(address(handler));
        bytes4[] memory actions = new bytes4[](4);
        actions[0] = handler.grant.selector;
        actions[1] = handler.revoke.selector;
        actions[2] = handler.deliverGrant.selector;
        actions[3] = handler.deliverRevoke.selector;
        targetSelector(FuzzSelector(address(handler), actions));

        // Every run starts with both permissions revoked for one subject, with stale grants still queued.
        handler.grant(0, true);
        handler.grant(0, false);
        handler.deliverGrant(0, true);
        handler.deliverGrant(0, false);
        handler.revoke(0);
        handler.deliverRevoke(0, true);
        handler.deliverRevoke(0, false);
    }

    function invariant_deliveredRevocationPermanentlyDeniesEveryAffectedPermission() public {
        for (uint256 i; i < 4; ++i) {
            address who = handler.subject(i);
            uint8 delivered = handler.revokesDelivered(who);
            if ((delivered & 1) != 0) {
                (ManagedPermission.State state,, uint64 attempt) = vault.permissions(who);
                assertEq(uint256(state), uint256(ManagedPermission.State.Revoked));
                assertGt(attempt, 0);
                vm.prank(who);
                (bool success,) = address(vault).call(abi.encodeCall(vault.withdraw, (who, 1 ether)));
                assertFalse(success);
            }
            if ((delivered & 2) != 0) {
                assertEq(manager.allowanceOf(who), 0);
                vm.prank(who);
                (bool success,) =
                    address(uniToken).call(abi.encodeCall(uniToken.transferFrom, (address(manager), who, 1 ether)));
                assertFalse(success);
            }
        }
    }
}
