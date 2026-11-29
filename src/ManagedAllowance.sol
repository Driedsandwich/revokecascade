// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IERC20} from "./DemoAsset.sol";
import {ManagedPermission} from "./ManagedPermission.sol";

/// @notice Owns the tokens it approves. Each subject gets one fixed, finite allowance.
contract ManagedAllowance is ManagedPermission {
    error EmptyAllowance();
    error ApprovalFailed();

    IERC20 public immutable asset;
    uint256 public immutable grantAmount;

    constructor(IPayable proxy_, address reactive_, IERC20 asset_, uint256 amount)
        payable
        ManagedPermission(proxy_, reactive_)
    {
        if (address(asset_) == address(0)) revert AddressRequired();
        if (amount == 0) revert EmptyAllowance();
        asset = asset_;
        grantAmount = amount;
    }

    function allowanceOf(address subject) external view returns (uint256) {
        return asset.allowance(address(this), subject);
    }

    function _grant(address subject) internal override {
        if (!asset.approve(subject, grantAmount)) revert ApprovalFailed();
    }

    function _revoke(address subject) internal override {
        if (!asset.approve(subject, 0)) revert ApprovalFailed();
    }
}
