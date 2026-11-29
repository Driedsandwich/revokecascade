// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {
    DeployBaseVault,
    DeployUnichainAllowance,
    DeployRoster,
    DeployCascade,
    FundRevokeCascade,
    TestnetScript
} from "../script/Deploy.s.sol";
import {CascadeReactive} from "../src/CascadeReactive.sol";
import {DemoToken} from "../src/DemoAsset.sol";
import {ManagedAllowance} from "../src/ManagedAllowance.sol";
import {RoleVault} from "../src/RoleVault.sol";
import {Roster} from "../src/Roster.sol";
import {MockCallbackProxy, MockService} from "./CascadeFixture.sol";

contract DeploymentTest is Test {
    uint256 private constant BASE = 84532;
    uint256 private constant UNI = 1301;
    uint256 private constant LASNA = 5318007;
    address private constant SERVICE = 0x0000000000000000000000000000000000fffFfF;
    address private constant BASE_PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address private constant UNI_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;

    function testDeploymentAndFundingScriptsUseExpectedTestnetConfig() public {
        uint256 localKey = uint256(keccak256("RevokeCascade deployment test account"));
        address deployer = vm.addr(localKey);
        vm.setEnv("DEPLOYER_PRIVATE_KEY", vm.toString(localKey));
        vm.setEnv("VAULT_DEPLOY_WEI", "4");
        vm.setEnv("ALLOWANCE_DEPLOY_WEI", "5");
        vm.setEnv("REACTIVE_DEPLOY_WEI", "6");
        vm.deal(deployer, 1 ether);
        bytes memory proxyCode = address(new MockCallbackProxy()).code;
        vm.etch(BASE_PROXY, proxyCode);
        vm.etch(UNI_PROXY, proxyCode);
        vm.etch(SERVICE, address(new MockService()).code);

        vm.chainId(BASE);
        (RoleVault vault, DemoToken vaultAsset) = new DeployBaseVault().run();
        assertEq(vaultAsset.balanceOf(address(vault)), 100 ether);
        assertEq(address(vault).balance, 4 wei);
        vm.setEnv("VAULT_ADDRESS", vm.toString(address(vault)));

        vm.chainId(UNI);
        (ManagedAllowance manager, DemoToken managerAsset) = new DeployUnichainAllowance().run();
        assertEq(managerAsset.balanceOf(address(manager)), 100 ether);
        assertEq(address(manager).balance, 5 wei);
        vm.setEnv("ALLOWANCE_MANAGER_ADDRESS", vm.toString(address(manager)));

        vm.chainId(BASE);
        Roster roster = new DeployRoster().run();
        assertEq(roster.owner(), deployer);
        assertEq(roster.scope(1).target, address(vault));
        assertEq(roster.scope(2).target, address(manager));
        vm.setEnv("ROSTER_ADDRESS", vm.toString(address(roster)));

        vm.chainId(LASNA);
        CascadeReactive reactive = new DeployCascade().run();
        vm.setEnv("CASCADE_REACTIVE_ADDRESS", vm.toString(address(reactive)));
        assertEq(address(reactive).balance, 6 wei);
        assertFalse(reactive.isReactVm());
        assertEq(reactive.roster(), address(roster));
        assertEq(reactive.vault(), address(vault));
        assertEq(reactive.allowanceManager(), address(manager));
        MockService service = MockService(payable(SERVICE));
        assertEq(service.subscriptionCount(address(reactive)), 2);

        FundRevokeCascade fund = new FundRevokeCascade();
        MockCallbackProxy(payable(BASE_PROXY)).setDebt(address(vault), 1 wei);
        MockCallbackProxy(payable(UNI_PROXY)).setDebt(address(manager), 2 wei);
        service.setDebt(address(reactive), 3 wei);
        vm.setEnv("VAULT_TOPUP_WEI", "5");
        vm.setEnv("ALLOWANCE_TOPUP_WEI", "6");
        vm.setEnv("REACTIVE_TOPUP_WEI", "7");
        vm.chainId(BASE);
        fund.run();
        vm.chainId(UNI);
        fund.run();
        vm.chainId(LASNA);
        fund.run();
        assertEq(MockCallbackProxy(payable(BASE_PROXY)).debt(address(vault)), 0);
        assertEq(MockCallbackProxy(payable(UNI_PROXY)).debt(address(manager)), 0);
        assertEq(service.debt(address(reactive)), 0);
        assertEq(address(vault).balance, 8 wei);
        assertEq(address(manager).balance, 9 wei);
        assertEq(address(reactive).balance, 10 wei);

        vm.prank(BASE_PROXY);
        vault.grant(deployer, address(0xDE1));
        vm.prank(UNI_PROXY);
        manager.grant(deployer, address(0xDE1));
        assertEq(manager.allowanceOf(address(0xDE1)), 5 ether);
    }

    function testDeploymentScriptsRejectWrongChain() public {
        DeployBaseVault script = new DeployBaseVault();
        vm.chainId(UNI);
        vm.expectRevert(abi.encodeWithSelector(TestnetScript.WrongChain.selector, BASE, UNI));
        script.run();
    }

    function testDeployCascadeRejectsMissingService() public {
        DeployCascade script = new DeployCascade();
        vm.chainId(LASNA);
        vm.expectRevert(abi.encodeWithSelector(TestnetScript.MissingContract.selector, SERVICE));
        script.run();
    }
}
