// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IERC20} from "./DemoAsset.sol";
import {ManagedPermission} from "./ManagedPermission.sol";

/// @notice Test token vault with a callback-managed withdrawal role.
contract RoleVault is ManagedPermission {
    error OperatorOnly();

    IERC20 public immutable asset;

    constructor(IPayable proxy_, address reactive_, IERC20 asset_) payable ManagedPermission(proxy_, reactive_) {
        if (address(asset_) == address(0)) revert AddressRequired();
        asset = asset_;
    }

    function withdraw(address recipient, uint256 amount) external {
        if (permissions[msg.sender].state != State.Granted) revert OperatorOnly();
        if (!asset.transfer(recipient, amount)) revert TransferFailed();
    }
}
