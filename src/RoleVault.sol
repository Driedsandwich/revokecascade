// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "./DemoAsset.sol";
import {ManagedPermission} from "./ManagedPermission.sol";

/// @notice Test token vault with a callback-managed withdrawal role.
contract RoleVault is ManagedPermission {
    error OperatorOnly();
    error TransferFailed();

    IERC20 public immutable asset;

    constructor(address proxy, address reactiveDeployer, IERC20 asset_)
        payable
        ManagedPermission(proxy, reactiveDeployer)
    {
        if (address(asset_) == address(0)) revert AddressRequired();
        asset = asset_;
    }

    function withdraw(address recipient, uint256 amount) external {
        if (permissions[msg.sender].state != State.Granted) revert OperatorOnly();
        if (!asset.transfer(recipient, amount)) revert TransferFailed();
    }
}
