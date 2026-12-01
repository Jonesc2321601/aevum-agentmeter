// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Meter} from "../src/Meter.sol";

/// @notice Deploy Meter against the canonical tUSD8 on Aevum Testnet (44005).
///   forge script script/Deploy.s.sol:DeployMeter \
///     --rpc-url https://rpc-test.qday.info --private-key $PK --broadcast
contract DeployMeter is Script {
    address constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (Meter meter) {
        require(block.chainid == 44005, "not Aevum testnet");
        vm.startBroadcast();
        meter = new Meter(IERC20(TUSD8));
        vm.stopBroadcast();
        console.log("Meter deployed at", address(meter));
        console.log("token", TUSD8);
    }
}