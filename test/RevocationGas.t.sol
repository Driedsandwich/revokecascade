// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {console2} from "forge-std/console2.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {CascadeFixture} from "./CascadeFixture.sol";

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
        vm.chainId(LASNA);
        vm.prank(SYSTEM_ADDRESS);
        uint256 beforeCall = gasleft();
        reactive.react(log);
        uint256 used = beforeCall - gasleft();
        assertLt(used, 900_000);
        console2.log("react two-destination revocation, caller measurement", used);
    }

    function testGasBaseVaultRevocation() public {
        ISystemContract.CallbackConfiguration_V_1_0[] memory callbacks = _react(origin);
        _measureDestination(callbacks[0]);
    }

    function testGasUnichainAllowanceRevocation() public {
        ISystemContract.CallbackConfiguration_V_1_0[] memory callbacks = _react(origin);
        _measureDestination(callbacks[1]);
    }

    function testGasBaseVaultGrant() public {
        ISystemContract.CallbackConfiguration_V_1_0[] memory callbacks = _react(_grantLog(OTHER, 1));
        _measureDestination(callbacks[0]);
    }

    function testGasUnichainAllowanceGrant() public {
        ISystemContract.CallbackConfiguration_V_1_0[] memory callbacks = _react(_grantLog(OTHER, 2));
        _measureDestination(callbacks[0]);
    }

    function _measureDestination(ISystemContract.CallbackConfiguration_V_1_0 memory callback) private {
        uint256 beforeDelivery = gasleft();
        _deliver(callback);
        uint256 used = beforeDelivery - gasleft();
        assertLt(used, callback.gasLimit);
        console2.log("callback delivery, mock caller measurement", used);
    }
}
