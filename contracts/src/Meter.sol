// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice EIP-3009 (USDC-style) signed transfers. tUSD8 on Aevum implements this.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title Meter
/// @notice Per-request stablecoin billing for APIs and agents ("tabs").
///
/// An agent opens a tab: it escrows a spend cap in tUSD8 and fixes the price per call.
/// The API provider then charges the tab per served request, one charge per request id,
/// never above the cap. Unspent funds stay reclaimable by the payer at any time.
///
/// Why this exists on Aevum: an agent that holds tUSD8 but no tQDAY cannot pay gas.
/// `openTabWithAuthorization` takes an EIP-3009 signature, so a relayer or the provider
/// itself can open the tab on the agent's behalf — the agent never sends a transaction.
///
/// Invariants enforced here:
///  - a request id can be charged at most once, per tab (no double billing on retries)
///  - total charged never exceeds the tab cap
///  - only the tab's provider can charge
///  - charges stop at `validUntil`
///  - the payer can close at any time and is refunded the unspent remainder
contract Meter {
    using SafeERC20 for IERC20;

    struct Tab {
        address payer;
        address provider;
        uint128 cap;
        uint128 pricePerCall;
        uint128 charged;
        uint64 validUntil;
        bool closed;
    }

    IERC20 public immutable token;

    mapping(bytes32 tabId => Tab) private _tabs;
    mapping(bytes32 tabId => mapping(bytes32 requestId => bool)) private _served;

    event TabOpened(
        bytes32 indexed tabId,
        address indexed payer,
        address indexed provider,
        uint128 cap,
        uint128 pricePerCall,
        uint64 validUntil
    );
    event Charged(
        bytes32 indexed tabId,
        address indexed provider,
        bytes32 indexed requestId,
        uint256 amount,
        uint256 chargedTotal
    );
    event TabClosed(bytes32 indexed tabId, address indexed payer, uint256 refunded);

    error TabExists(bytes32 tabId);
    error UnknownTab(bytes32 tabId);
    error TabClosedError(bytes32 tabId);
    error NotProvider(address caller);
    error CapExceeded(uint256 requested, uint256 remaining);
    error RequestAlreadyServed(bytes32 requestId);
    error TabExpired(uint64 validUntil);
    error InvalidTab();
    error ZeroAddress();

    constructor(IERC20 token_) {
        if (address(token_) == address(0)) revert ZeroAddress();
        token = token_;
    }

    // ---------------------------------------------------------------------
    // Opening a tab
    // ---------------------------------------------------------------------

    /// @notice Open a tab by approving this contract and calling directly (payer pays gas).
    /// @param cap Maximum total the provider may charge over the tab's life.
    /// @param pricePerCall Price of one billable unit (one request unless `charge` says otherwise).
    function openTab(bytes32 tabId, address provider, uint128 cap, uint128 pricePerCall, uint64 validUntil)
        external
    {
        _open(tabId, msg.sender, provider, cap, pricePerCall, validUntil);
        token.safeTransferFrom(msg.sender, address(this), cap);
    }

    /// @notice Open a tab with an EIP-3009 authorization signed off-chain, submitted by anyone.
    ///         The payer needs tUSD8 but no native gas: a relayer or the provider can land this.
    function openTabWithAuthorization(
        bytes32 tabId,
        address payer,
        address provider,
        uint128 cap,
        uint128 pricePerCall,
        uint64 validUntil,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        _open(tabId, payer, provider, cap, pricePerCall, validUntil);
        IERC3009(address(token)).receiveWithAuthorization(
            payer, address(this), cap, validAfter, validBefore, nonce, v, r, s
        );
    }

    function _open(
        bytes32 tabId,
        address payer,
        address provider,
        uint128 cap,
        uint128 pricePerCall,
        uint64 validUntil
    ) private {
        if (payer == address(0) || provider == address(0)) revert ZeroAddress();
        if (cap == 0 || pricePerCall == 0 || pricePerCall > cap) revert InvalidTab();
        if (validUntil <= block.timestamp) revert InvalidTab();
        if (_tabs[tabId].payer != address(0)) revert TabExists(tabId);

        _tabs[tabId] = Tab({
            payer: payer,
            provider: provider,
            cap: cap,
            pricePerCall: pricePerCall,
            charged: 0,
            validUntil: validUntil,
            closed: false
        });

        emit TabOpened(tabId, payer, provider, cap, pricePerCall, validUntil);
    }

    // ---------------------------------------------------------------------
    // Billing
    // ---------------------------------------------------------------------

    /// @notice Charge one served request against a tab. Provider only.
    /// @param units Number of billable units (1 = a single request at `pricePerCall`).
    function charge(bytes32 tabId, bytes32 requestId, uint128 units) external {
        _charge(tabId, requestId, units, msg.sender);
    }

    /// @notice Charge several served requests in one transaction (same rules per request).
    function chargeBatch(bytes32 tabId, bytes32[] calldata requestIds, uint128 unitsPerRequest) external {
        for (uint256 i = 0; i < requestIds.length; i++) {
            _charge(tabId, requestIds[i], unitsPerRequest, msg.sender);
        }
    }

    function _charge(bytes32 tabId, bytes32 requestId, uint128 units, address caller) private {
        Tab storage tab = _tabs[tabId];
        if (tab.payer == address(0)) revert UnknownTab(tabId);
        if (tab.closed) revert TabClosedError(tabId);
        if (caller != tab.provider) revert NotProvider(caller);
        if (block.timestamp > tab.validUntil) revert TabExpired(tab.validUntil);
        if (_served[tabId][requestId]) revert RequestAlreadyServed(requestId);

        uint256 amount = uint256(tab.pricePerCall) * units;
        uint256 left = uint256(tab.cap) - uint256(tab.charged);
        if (amount > left) revert CapExceeded(amount, left);

        _served[tabId][requestId] = true;
        tab.charged = uint128(uint256(tab.charged) + amount);

        emit Charged(tabId, tab.provider, requestId, amount, tab.charged);

        token.safeTransfer(tab.provider, amount);
    }

    // ---------------------------------------------------------------------
    // Closing / views
    // ---------------------------------------------------------------------

    /// @notice Close a tab and refund the unspent remainder to the payer. Callable by the payer.
    function closeTab(bytes32 tabId) external {
        Tab storage tab = _tabs[tabId];
        if (tab.payer == address(0)) revert UnknownTab(tabId);
        if (tab.closed) revert TabClosedError(tabId);
        if (msg.sender != tab.payer) revert NotProvider(msg.sender);

        tab.closed = true;
        uint256 refund = uint256(tab.cap) - uint256(tab.charged);
        emit TabClosed(tabId, tab.payer, refund);
        if (refund > 0) token.safeTransfer(tab.payer, refund);
    }

    function getTab(bytes32 tabId) external view returns (Tab memory) {
        return _tabs[tabId];
    }

    function remaining(bytes32 tabId) external view returns (uint256) {
        Tab storage tab = _tabs[tabId];
        if (tab.payer == address(0)) return 0;
        return uint256(tab.cap) - uint256(tab.charged);
    }

    function isRequestServed(bytes32 tabId, bytes32 requestId) external view returns (bool) {
        return _served[tabId][requestId];
    }
}