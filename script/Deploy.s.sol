// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script} from "forge-std/Script.sol";
import {AbstractPayer} from "reactive-lib/abstract-base/AbstractPayer.sol";
import {CascadeReactive} from "../src/CascadeReactive.sol";
import {DemoToken} from "../src/DemoAsset.sol";
import {ManagedAllowance} from "../src/ManagedAllowance.sol";
import {RoleVault} from "../src/RoleVault.sol";
import {Roster} from "../src/Roster.sol";
import {Scopes} from "../src/Scopes.sol";

abstract contract TestnetScript is Script {
    error WrongChain(uint256 expected, uint256 actual);
    error MissingContract(address target);
    error UnexpectedChainConfig();
    error MissingReactiveService();
    error FundingFailed();

    function _config() internal view returns (string memory) {
        return vm.readFile("config/chains.json");
    }

    function _requireChain(string memory config, string memory key, uint256 expected) internal view {
        uint256 configured = vm.parseJsonUint(config, string.concat(key, ".chainId"));
        if (configured != expected) revert UnexpectedChainConfig();
        if (block.chainid != configured) revert WrongChain(configured, block.chainid);
    }

    function _requireContract(address target) internal view {
        if (target.code.length == 0) revert MissingContract(target);
    }

    function _fund(address payable target, uint256 amount) internal {
        _requireContract(target);
        if (amount == 0) return;
        (bool sent,) = target.call{value: amount}("");
        if (!sent) revert FundingFailed();
    }
}

contract DeployBaseVault is TestnetScript {
    function run() external returns (RoleVault vault, DemoToken asset) {
        string memory config = _config();
        _requireChain(config, ".destinations.baseSepolia", Scopes.BASE_SEPOLIA);
        address proxy = vm.parseJsonAddress(config, ".destinations.baseSepolia.callbackProxy");
        _requireContract(proxy);
        uint256 key = vm.envUint("DEPLOYER_PRIVATE_KEY");
        uint256 endowment = vm.envOr("VAULT_DEPLOY_WEI", uint256(0));

        vm.startBroadcast(key);
        asset = new DemoToken(100 ether);
        vault = new RoleVault{value: endowment}(proxy, vm.addr(key), asset);
        require(asset.transfer(address(vault), 100 ether));
        vm.stopBroadcast();
    }
}

contract DeployUnichainAllowance is TestnetScript {
    function run() external returns (ManagedAllowance manager, DemoToken asset) {
        string memory config = _config();
        _requireChain(config, ".destinations.unichainSepolia", Scopes.UNICHAIN_SEPOLIA);
        address proxy = vm.parseJsonAddress(config, ".destinations.unichainSepolia.callbackProxy");
        _requireContract(proxy);
        uint256 key = vm.envUint("DEPLOYER_PRIVATE_KEY");
        uint256 endowment = vm.envOr("ALLOWANCE_DEPLOY_WEI", uint256(0));

        vm.startBroadcast(key);
        asset = new DemoToken(100 ether);
        manager = new ManagedAllowance{value: endowment}(proxy, vm.addr(key), asset, 5 ether);
        require(asset.transfer(address(manager), 100 ether));
        vm.stopBroadcast();
    }
}

contract DeployRoster is TestnetScript {
    function run() external returns (Roster roster) {
        _requireChain(_config(), ".destinations.baseSepolia", Scopes.BASE_SEPOLIA);
        address vault = vm.envAddress("VAULT_ADDRESS");
        address manager = vm.envAddress("ALLOWANCE_MANAGER_ADDRESS");
        _requireContract(vault);

        vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        roster = new Roster(vault, manager);
        vm.stopBroadcast();
    }
}

contract DeployCascade is TestnetScript {
    // This must match SERVICE_ADDR in reactive-lib v0.1.1.
    address private constant LASNA_SERVICE = 0x0000000000000000000000000000000000fffFfF;

    /// @dev If on-chain simulation fails, run:
    /// forge script script/Deploy.s.sol:DeployCascade --rpc-url lasna --broadcast --skip-simulation
    function run() external returns (CascadeReactive reactive) {
        _requireChain(_config(), ".reactive", 5318007);
        _requireContract(LASNA_SERVICE);
        address roster = vm.envAddress("ROSTER_ADDRESS");
        address vault = vm.envAddress("VAULT_ADDRESS");
        address manager = vm.envAddress("ALLOWANCE_MANAGER_ADDRESS");
        uint256 endowment = vm.envOr("REACTIVE_DEPLOY_WEI", uint256(0));

        vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        reactive = new CascadeReactive{value: endowment}(roster, vault, manager);
        vm.stopBroadcast();
        if (reactive.isReactVm()) revert MissingReactiveService();
    }
}

contract FundRevokeCascade is TestnetScript {
    /// @dev If Lasna transaction simulation fails, top up with cast send and call coverDebt() separately.
    function run() external {
        string memory config = _config();
        address payable target;
        uint256 amount;
        if (block.chainid == Scopes.BASE_SEPOLIA) {
            _requireChain(config, ".destinations.baseSepolia", Scopes.BASE_SEPOLIA);
            target = payable(vm.envAddress("VAULT_ADDRESS"));
            amount = vm.envUint("VAULT_TOPUP_WEI");
        } else if (block.chainid == Scopes.UNICHAIN_SEPOLIA) {
            _requireChain(config, ".destinations.unichainSepolia", Scopes.UNICHAIN_SEPOLIA);
            target = payable(vm.envAddress("ALLOWANCE_MANAGER_ADDRESS"));
            amount = vm.envUint("ALLOWANCE_TOPUP_WEI");
        } else {
            _requireChain(config, ".reactive", 5318007);
            target = payable(vm.envAddress("CASCADE_REACTIVE_ADDRESS"));
            amount = vm.envUint("REACTIVE_TOPUP_WEI");
        }

        vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        _fund(target, amount);
        AbstractPayer(target).coverDebt();
        vm.stopBroadcast();
    }
}
