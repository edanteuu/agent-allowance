// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {AgentAllowance} from "../src/AgentAllowance.sol";

/// @notice Deploy AgentAllowance to Aevum testnet (chain 44005).
/// Run with a Foundry keystore account and legacy transactions, e.g.:
///   forge script script/Deploy.s.sol --rpc-url aevum --account aevum-deployer --legacy --broadcast
/// TOKEN defaults to the real tUSD8; OWNER defaults to the deployer.
contract Deploy is Script {
    address internal constant REAL_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (AgentAllowance vault) {
        address token = vm.envOr("TOKEN", REAL_TUSD8);
        address owner = vm.envOr("OWNER", msg.sender);
        vm.startBroadcast();
        vault = new AgentAllowance(token, owner);
        vm.stopBroadcast();
        console.log("AgentAllowance deployed:", address(vault));
        console.log("Token (tUSD8):", token);
        console.log("Owner:", owner);
        console.log("Chain ID:", block.chainid);
    }
}
