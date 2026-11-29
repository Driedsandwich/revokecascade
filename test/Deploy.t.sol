// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {CascadeReactive} from "../src/CascadeReactive.sol";
import {Roster} from "../src/Roster.sol";
import {CascadeFixture, MockCallbackProxy} from "./CascadeFixture.sol";

contract DeploymentTest is CascadeFixture {
    function testDeploymentAndFundingUseExpectedTestnetConfig() public {
        string memory config = vm.readFile("config/chains.json");
        assertEq(vm.parseJsonUint(config, ".destinations.baseSepolia.chainId"), BASE);
        assertEq(vm.parseJsonUint(config, ".destinations.unichainSepolia.chainId"), UNI);
        assertEq(vm.parseJsonUint(config, ".reactive.chainId"), LASNA);
        assertEq(vm.parseJsonAddress(config, ".reactive.systemContract"), SYSTEM_ADDRESS);
        assertEq(vm.parseJsonAddress(config, ".destinations.baseSepolia.callbackProxy"), BASE_PROXY);
        assertEq(vm.parseJsonAddress(config, ".destinations.unichainSepolia.callbackProxy"), UNI_PROXY);
        assertEq(roster.owner(), address(this));
        assertEq(reactive.owner(), address(this));
        assertEq(reactive.roster(), address(roster));
        assertEq(roster.scope(1).target, address(vault));
        assertEq(roster.scope(2).target, address(manager));
        assertEq(reactive.vault(), address(vault));
        assertEq(reactive.allowanceManager(), address(manager));
        assertEq(vault._CALLBACK_SENDER(), address(reactive));
        assertEq(manager._CALLBACK_SENDER(), address(reactive));
        assertEq(address(vault._SERVICE_PROVIDER()), BASE_PROXY);
        assertEq(address(manager._SERVICE_PROVIDER()), UNI_PROXY);
        assertEq(baseToken.balanceOf(address(vault)), 100 ether);
        assertEq(uniToken.balanceOf(address(manager)), 100 ether);

        MockCallbackProxy baseProxy = MockCallbackProxy(payable(BASE_PROXY));
        MockCallbackProxy uniProxy = MockCallbackProxy(payable(UNI_PROXY));
        baseProxy.setDebt(address(vault), 1 wei);
        uniProxy.setDebt(address(manager), 2 wei);
        system.setDebt(address(reactive), 3 wei);
        vm.chainId(BASE);
        baseProxy.depositTo{value: 5 wei}(address(vault));
        vm.chainId(UNI);
        uniProxy.depositTo{value: 6 wei}(address(manager));
        vm.chainId(LASNA);
        (bool transferred,) = address(reactive).call{value: 5 wei}("");
        assertTrue(transferred);
        assertEq(system.debt(address(reactive)), 3 wei);
        assertEq(system.reserves(address(reactive)), 0);
        system.depositTo{value: 7 wei}(address(reactive));

        assertEq(baseProxy.debt(address(vault)), 0);
        assertEq(uniProxy.debt(address(manager)), 0);
        assertEq(system.debt(address(reactive)), 0);
        assertEq(baseProxy.reserves(address(vault)), 4 wei);
        assertEq(uniProxy.reserves(address(manager)), 4 wei);
        assertEq(system.reserves(address(reactive)), 4 wei);
        assertEq(address(vault).balance, 0);
        assertEq(address(manager).balance, 0);
        assertEq(address(reactive).balance, 5 wei);
        _applyGrant(SUBJECT, 2);
        assertEq(manager.allowanceOf(SUBJECT), 5 ether);
    }

    function testOnlyOwnersCanConfigureDestinationsAndGrantsWaitForConfiguration() public {
        vm.chainId(BASE);
        Roster unconfiguredRoster = new Roster();
        vm.expectRevert(Roster.DestinationsNotSet.selector);
        unconfiguredRoster.grant(SUBJECT, 1);
        vm.expectRevert(Roster.OwnerOnly.selector);
        vm.prank(OTHER);
        unconfiguredRoster.setDestinations(address(vault), address(manager));
        vm.expectRevert(Roster.AddressRequired.selector);
        unconfiguredRoster.setDestinations(address(0), address(manager));
        unconfiguredRoster.setDestinations(address(vault), address(manager));
        vm.expectRevert(Roster.DestinationsAlreadySet.selector);
        unconfiguredRoster.setDestinations(OTHER, address(manager));

        vm.chainId(LASNA);
        CascadeReactive unconfiguredReactive = new CascadeReactive(address(unconfiguredRoster));
        vm.expectRevert(CascadeReactive.OwnerOnly.selector);
        vm.prank(OTHER);
        unconfiguredReactive.setDestinations(address(vault), address(manager));
        vm.expectRevert(CascadeReactive.AddressRequired.selector);
        unconfiguredReactive.setDestinations(address(vault), address(0));
        unconfiguredReactive.setDestinations(address(vault), address(manager));
        vm.expectRevert(CascadeReactive.DestinationsAlreadySet.selector);
        unconfiguredReactive.setDestinations(address(vault), OTHER);
    }

    function testDeployCascadeRequiresOmniSystem() public {
        vm.chainId(LASNA);
        vm.etch(SYSTEM_ADDRESS, "");
        vm.expectRevert();
        new CascadeReactive(address(roster));
    }
}
