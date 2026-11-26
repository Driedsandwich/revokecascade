// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {console2} from "forge-std/console2.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {CascadeFixture, TestTransport} from "./CascadeFixture.sol";
import {ManagedPermission} from "../src/ManagedPermission.sol";

contract RevocationGasTest is CascadeFixture {
    IReactive.LogRecord private origin;

    function setUp() public override {
        super.setUp();
        _applyGrant(SUBJECT, 1);
        _applyGrant(SUBJECT, 2);
        origin = _revokeLog(SUBJECT);
    }

    function testGasReactRevocationTwoDestinations() public {
        IReactive.LogRecord memory log = origin;
        uint256 beforeCall = gasleft();
        reactVm.react(log);
        uint256 used = beforeCall - gasleft();
        assertLt(used, 900_000);
        console2.log("react two-destination revocation, caller measurement", used);
    }

    function testGasBaseVaultRevocation() public {
        _measureDestination(BASE, address(vault));
    }

    function testGasUnichainAllowanceRevocation() public {
        _measureDestination(UNI, address(manager));
    }

    function _measureDestination(uint256 chain, address target) private {
        bytes memory payload = abi.encodeCall(ManagedPermission.revoke, (address(0), SUBJECT, uint64(1)));
        TestTransport.Callback memory callback = TestTransport.Callback(chain, target, 150_000, payload);
        uint256 beforeDelivery = gasleft();
        _deliver(callback);
        uint256 used = beforeDelivery - gasleft();
        assertLt(used, 150_000);
        console2.log("revocation callback delivery, mock caller measurement", used);
    }
}
