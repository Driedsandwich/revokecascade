// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {console2} from "forge-std/console2.sol";
import {Vm} from "forge-std/Vm.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {CascadeFixture, TestTransport} from "./CascadeFixture.sol";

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
        Vm.Log[] memory logs = _react(origin);
        _measureDestination(_callback(logs[0]));
    }

    function testGasUnichainAllowanceRevocation() public {
        Vm.Log[] memory logs = _react(origin);
        _measureDestination(_callback(logs[1]));
    }

    function testGasBaseVaultGrant() public {
        Vm.Log[] memory logs = _react(_grantLog(OTHER, 1));
        _measureDestination(_callback(logs[0]));
    }

    function testGasUnichainAllowanceGrant() public {
        Vm.Log[] memory logs = _react(_grantLog(OTHER, 2));
        _measureDestination(_callback(logs[0]));
    }

    function _measureDestination(TestTransport.Callback memory callback) private {
        uint256 beforeDelivery = gasleft();
        _deliver(callback);
        uint256 used = beforeDelivery - gasleft();
        assertLt(used, callback.gasLimit);
        console2.log("callback delivery, mock caller measurement", used);
    }
}
