// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Meter} from "../../src/Meter.sol";
import {Signing} from "../Signing.sol";

interface ITUSD8 is IERC20 {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function authorizationState(address, bytes32) external view returns (bool);
}

/// @notice Meter against the REAL tUSD8 on Aevum testnet (chain 44005).
///         forge test --match-contract MeterForkTest --fork-url https://rpc-test.qday.info
contract MeterForkTest is Test {
    ITUSD8 constant TUSD8 = ITUSD8(0x456569838f1d43009A91ebA4263147Afd7233483);

    Meter meter;
    address payer;
    uint256 payerKey;
    address provider = makeAddr("provider");

    bytes32 constant TAB = keccak256("fork-tab");
    uint128 constant CAP = 3e6;
    uint128 constant PRICE = 20_000;

    function setUp() public {
        require(block.chainid == 44005, "run with --fork-url https://rpc-test.qday.info");
        meter = new Meter(TUSD8);
        (payer, payerKey) = makeAddrAndKey("forkpayer");
        deal(address(TUSD8), payer, 10e6);
    }

    function test_realTusd8_openChargeClose() public {
        vm.startPrank(payer);
        TUSD8.approve(address(meter), CAP);
        meter.openTab(TAB, provider, CAP, PRICE, uint64(block.timestamp + 1 days));
        vm.stopPrank();

        assertEq(TUSD8.balanceOf(address(meter)), CAP);

        vm.prank(provider);
        meter.charge(TAB, keccak256("fork-req-1"), 2);
        assertEq(TUSD8.balanceOf(provider), PRICE * 2);

        uint256 payerBefore = TUSD8.balanceOf(payer);
        vm.prank(payer);
        meter.closeTab(TAB);
        assertEq(TUSD8.balanceOf(payer), payerBefore + (CAP - 2 * PRICE));
        assertEq(TUSD8.balanceOf(address(meter)), 0);
    }

    function test_realTusd8_gaslessOpen() public {
        bytes32 tabId = keccak256("fork-gasless");
        bytes32 nonceHash = keccak256(abi.encodePacked(uint256(424242)));
        Signing.Auth memory a = Signing.Auth({
            from: payer,
            to: address(meter),
            value: CAP,
            validAfter: block.timestamp - 1,
            validBefore: block.timestamp + 1 hours,
            nonce: nonceHash
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, payerKey, TUSD8.DOMAIN_SEPARATOR(), a);

        address relayer = makeAddr("relayer");
        vm.prank(relayer);
        meter.openTabWithAuthorization(
            tabId, payer, provider, CAP, PRICE, uint64(block.timestamp + 1 days),
            a.validAfter, a.validBefore, nonceHash, v, r, s
        );

        assertEq(TUSD8.balanceOf(address(meter)), CAP);
        vm.prank(provider);
        meter.charge(tabId, keccak256("fork-gasless-req"), 1);
        assertEq(TUSD8.balanceOf(provider), PRICE);
    }
}