// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {AgentAllowance} from "../src/AgentAllowance.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @notice Local demo seed for `anvil --hardfork shanghai` (port 8555).
/// Deploys MockTUSD8 + AgentAllowance, funds the vault with 5 tUSD8 and
/// grants the demo agent a $2 / $0.50-per-tx / $1-per-day allowance for
/// two demo services. Uses anvil's public test keys — local only.
contract DeployLocal is Script {
    // anvil default accounts 0, 1, 2 (public test keys, never use on a real network)
    address internal constant OWNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address internal constant AGENT = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    address internal constant DATA_FEED = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;
    address internal constant WEATHER_API = 0x90F79bf6EB2c4f870365E785982E1f101E93b906;

    function run() external {
        vm.startBroadcast();
        MockTUSD8 token = new MockTUSD8();
        AgentAllowance vault = new AgentAllowance(address(token), OWNER);
        token.mint(OWNER, 100e6);
        token.approve(address(vault), 100e6);
        vault.deposit(5e6);
        vault.setAllowance(AGENT, 2e6, 500_000, 1e6, uint64(block.timestamp + 1 days));
        vault.setServiceAllowed(AGENT, DATA_FEED, true);
        vault.setServiceAllowed(AGENT, WEATHER_API, true);
        vm.stopBroadcast();
        console.log("MockTUSD8:", address(token));
        console.log("AgentAllowance:", address(vault));
        console.log("Owner:", OWNER);
        console.log("Agent:", AGENT);
        console.log("DataFeed service:", DATA_FEED);
        console.log("WeatherAPI service:", WEATHER_API);
    }
}
