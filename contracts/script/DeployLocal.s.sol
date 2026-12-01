// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Meter} from "../src/Meter.sol";
import {MockUSD8} from "../src/mocks/MockUSD8.sol";

/// @notice Fully offline demo deployment: a local chain (id 44005, Shanghai EVM) with a
///         6-decimal stand-in for tUSD8 and Meter on top of it. No faucet, no testnet, no keys
///         beyond anvil's well-known development accounts.
///
///   anvil --chain-id 44005 --hardfork shanghai --port 8546
///   forge script script/DeployLocal.s.sol:DeployLocal \
///     --rpc-url http://127.0.0.1:8546 \
///     --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
///     --broadcast
///
/// Prints the two addresses the demo scripts read back:
///   TOKEN=0x…  METER=0x…
contract DeployLocal is Script {
    uint256 constant TUSD8_TO_DEPLOYER = 1_000_000_000; // 1,000 tUSD8 at 6 decimals

    function run() external returns (MockUSD8 token, Meter meter) {
        require(block.chainid == 44005, "not chain 44005");
        vm.startBroadcast();
        token = new MockUSD8();
        meter = new Meter(IERC20(address(token)));
        token.mint(msg.sender, TUSD8_TO_DEPLOYER);
        vm.stopBroadcast();
        console.log("TOKEN=%s", address(token));
        console.log("METER=%s", address(meter));
    }
}