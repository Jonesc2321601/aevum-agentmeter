// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Meter} from "../src/Meter.sol";
import {MockUSD8} from "../src/mocks/MockUSD8.sol";
import {Signing} from "./Signing.sol";

contract MeterTest is Test {
    MockUSD8 token;
    Meter meter;

    address payer;
    uint256 payerKey;
    address provider = makeAddr("provider");
    address stranger = makeAddr("stranger");

    bytes32 constant TAB = keccak256("tab-1");
    uint128 constant CAP = 5e6; // 5 tUSD8
    uint128 constant PRICE = 25_000; // 0.025 tUSD8 per request
    uint64 validUntil;

    function setUp() public {
        token = new MockUSD8();
        meter = new Meter(token);
        (payer, payerKey) = makeAddrAndKey("payer");
        token.mint(payer, 100e6);
        validUntil = uint64(block.timestamp + 1 days);
        vm.prank(payer);
        token.approve(address(meter), type(uint256).max);
    }

    function _open() internal {
        vm.prank(payer);
        meter.openTab(TAB, provider, CAP, PRICE, validUntil);
    }

    function test_open_escrowsCap() public {
        _open();
        assertEq(token.balanceOf(address(meter)), CAP);
        assertEq(token.balanceOf(payer), 100e6 - CAP);
        Meter.Tab memory t = meter.getTab(TAB);
        assertEq(t.payer, payer);
        assertEq(t.provider, provider);
        assertEq(t.cap, CAP);
        assertEq(t.pricePerCall, PRICE);
        assertEq(t.charged, 0);
        assertEq(meter.remaining(TAB), CAP);
    }

    function test_charge_movesFundsToProvider() public {
        _open();
        bytes32 req = keccak256("req-1");
        vm.prank(provider);
        meter.charge(TAB, req, 1);

        assertEq(token.balanceOf(provider), PRICE);
        assertEq(meter.remaining(TAB), CAP - PRICE);
        assertTrue(meter.isRequestServed(TAB, req));
        assertEq(meter.getTab(TAB).charged, PRICE);
    }

    function test_charge_unitsMultiply() public {
        _open();
        vm.prank(provider);
        meter.charge(TAB, keccak256("req-u"), 4);
        assertEq(token.balanceOf(provider), PRICE * 4);
    }

    function test_charge_revertsForNonProvider() public {
        _open();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Meter.NotProvider.selector, stranger));
        meter.charge(TAB, keccak256("req-x"), 1);
    }

    function test_charge_revertsOnReplay() public {
        _open();
        bytes32 req = keccak256("req-dup");
        vm.prank(provider);
        meter.charge(TAB, req, 1);
        vm.prank(provider);
        vm.expectRevert(abi.encodeWithSelector(Meter.RequestAlreadyServed.selector, req));
        meter.charge(TAB, req, 1);
    }

    function test_charge_revertsAboveCap() public {
        _open();
        uint128 units = uint128(CAP / PRICE); // exactly fills the cap
        vm.prank(provider);
        meter.charge(TAB, keccak256("fill"), units);
        assertEq(meter.remaining(TAB), 0);

        vm.prank(provider);
        vm.expectRevert(abi.encodeWithSelector(Meter.CapExceeded.selector, PRICE, 0));
        meter.charge(TAB, keccak256("over"), 1);
    }

    function test_charge_revertsAfterExpiry() public {
        _open();
        vm.warp(validUntil + 1);
        vm.prank(provider);
        vm.expectRevert(abi.encodeWithSelector(Meter.TabExpired.selector, validUntil));
        meter.charge(TAB, keccak256("late"), 1);
    }

    function test_charge_revertsOnUnknownTab() public {
        vm.prank(provider);
        vm.expectRevert(abi.encodeWithSelector(Meter.UnknownTab.selector, keccak256("nope")));
        meter.charge(keccak256("nope"), keccak256("r"), 1);
    }

    function test_close_refundsRemainder() public {
        _open();
        vm.prank(provider);
        meter.charge(TAB, keccak256("r1"), 2);

        uint256 before = token.balanceOf(payer);
        vm.prank(payer);
        meter.closeTab(TAB);

        assertEq(token.balanceOf(payer), before + (CAP - 2 * PRICE));
        assertTrue(meter.getTab(TAB).closed);
        assertEq(token.balanceOf(address(meter)), 0);
    }

    function test_close_onlyPayer() public {
        _open();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Meter.NotProvider.selector, stranger));
        meter.closeTab(TAB);
    }

    function test_charge_revertsAfterClose() public {
        _open();
        vm.prank(payer);
        meter.closeTab(TAB);
        vm.prank(provider);
        vm.expectRevert(abi.encodeWithSelector(Meter.TabClosedError.selector, TAB));
        meter.charge(TAB, keccak256("post-close"), 1);
    }

    function test_open_revertsOnDuplicateTabId() public {
        _open();
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(Meter.TabExists.selector, TAB));
        meter.openTab(TAB, provider, CAP, PRICE, validUntil);
    }

    function test_open_revertsOnBadParams() public {
        vm.startPrank(payer);
        vm.expectRevert(Meter.InvalidTab.selector);
        meter.openTab(keccak256("a"), provider, 0, PRICE, validUntil);
        vm.expectRevert(Meter.InvalidTab.selector);
        meter.openTab(keccak256("b"), provider, PRICE - 1, PRICE, validUntil);
        vm.expectRevert(Meter.InvalidTab.selector);
        meter.openTab(keccak256("c"), provider, CAP, PRICE, uint64(block.timestamp));
        vm.expectRevert(Meter.ZeroAddress.selector);
        meter.openTab(keccak256("d"), address(0), CAP, PRICE, validUntil);
        vm.stopPrank();
    }

    /// The point of the design: an agent with tUSD8 but no tQDAY opens a tab via a relayer.
    function test_openWithAuthorization_relayerPaysGas() public {
        bytes32 tabId = keccak256("gasless-tab");
        uint256 nonce = 7;
        bytes32 nonceHash = keccak256(abi.encodePacked(nonce));

        Signing.Auth memory a = Signing.Auth({
            from: payer,
            to: address(meter),
            value: CAP,
            validAfter: block.timestamp - 1,
            validBefore: block.timestamp + 1 hours,
            nonce: nonceHash
        });
        (uint8 v, bytes32 r, bytes32 s) = Signing.signReceive(vm, payerKey, token.DOMAIN_SEPARATOR(), a);

        // stranger (relayer) lands the transaction; payer signs nothing on-chain and holds no gas
        vm.prank(stranger);
        meter.openTabWithAuthorization(
            tabId,
            payer,
            provider,
            CAP,
            PRICE,
            validUntil,
            a.validAfter,
            a.validBefore,
            nonceHash,
            v,
            r,
            s
        );

        assertEq(token.balanceOf(address(meter)), CAP);
        vm.prank(provider);
        meter.charge(tabId, keccak256("req-g"), 1);
        assertEq(token.balanceOf(provider), PRICE);
    }

    function test_chargeBatch_servesManyRequests() public {
        _open();
        bytes32[] memory ids = new bytes32[](3);
        ids[0] = keccak256("b1");
        ids[1] = keccak256("b2");
        ids[2] = keccak256("b3");
        vm.prank(provider);
        meter.chargeBatch(TAB, ids, 1);
        assertEq(token.balanceOf(provider), PRICE * 3);
        assertEq(meter.remaining(TAB), CAP - PRICE * 3);
    }

    function testFuzz_chargedNeverExceedsCap(uint128 units) public {
        _open();
        uint128 capped = uint128(bound(units, 1, type(uint128).max));
        vm.prank(provider);
        try meter.charge(TAB, keccak256(abi.encode(units)), capped) {
            assertLe(meter.getTab(TAB).charged, CAP);
        } catch {
            assertLe(meter.getTab(TAB).charged, CAP);
        }
    }
}