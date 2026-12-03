// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentAllowance} from "../src/AgentAllowance.sol";
import {MockTUSD8} from "../src/MockTUSD8.sol";

/// @notice Every policy rule in AgentAllowance as an executable test,
/// including the failure scenes shown in the demo: over-cap, off-allowlist,
/// expired, paused, revoked, replayed and tampered payments all revert
/// with a specific error instead of moving funds.
contract AgentAllowanceTest is Test {
    MockTUSD8 internal token;
    AgentAllowance internal vault;

    uint256 internal ownerKey = 0xA11CE;
    uint256 internal agentKey = 0xA6E17;
    uint256 internal relayerKey = 0xBE1A7;
    address internal owner;
    address internal agent;
    address internal relayer;
    address internal dataFeed = address(0xDA7A);
    address internal weatherApi = address(0x9EA7);
    address internal stranger = address(0x57A9);

    uint256 internal constant ONE = 1e6; // 1 tUSD8 (6 decimals)
    uint64 internal expiry;

    function setUp() public {
        vm.warp(1_700_000_000); // sane wall clock so time-window math never underflows
        owner = vm.addr(ownerKey);
        agent = vm.addr(agentKey);
        relayer = vm.addr(relayerKey);
        token = new MockTUSD8();
        vault = new AgentAllowance(address(token), owner);
        expiry = uint64(block.timestamp + 1 days);

        token.mint(owner, 100 * ONE);
        vm.startPrank(owner);
        token.approve(address(vault), 100 * ONE);
        vault.deposit(5 * ONE);
        // Demo grant: $2 total, $0.50 per payment, $1 per day, 24h expiry.
        vault.setAllowance(agent, 2 * ONE, ONE / 2, ONE, expiry);
        vault.setServiceAllowed(agent, dataFeed, true);
        vault.setServiceAllowed(agent, weatherApi, true);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------

    function _signSpend(
        uint256 key,
        address agent_,
        address service,
        uint256 amount,
        bytes32 orderId,
        uint256 validAfter,
        uint256 validBefore
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 digest = vault.spendDigest(agent_, service, amount, orderId, validAfter, validBefore);
        return vm.sign(key, digest);
    }

    function _gaslessSpend(address service, uint256 amount, bytes32 orderId) internal {
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signSpend(agentKey, agent, service, amount, orderId, validAfter, validBefore);
        vm.prank(relayer);
        vault.spendWithAuthorization(agent, service, amount, orderId, validAfter, validBefore, v, r, s);
    }

    // ---------------------------------------------------------------
    // Happy paths
    // ---------------------------------------------------------------

    function test_DirectSpendPaysServiceAndWritesExactReceipt() public {
        bytes32 orderId = keccak256("order-1");
        vm.prank(agent);
        vault.spend(dataFeed, ONE / 10, orderId);

        assertEq(token.balanceOf(dataFeed), ONE / 10);
        (bool paid, address service, uint256 amount, uint256 ts) = vault.paymentOf(agent, orderId);
        assertTrue(paid);
        assertEq(service, dataFeed);
        assertEq(amount, ONE / 10, "receipt stores the exact amount");
        assertEq(ts, block.timestamp);
        assertEq(vault.remainingTotal(agent), 2 * ONE - ONE / 10);
        assertEq(vault.remainingToday(agent), ONE - ONE / 10);
    }

    function test_GaslessSpendViaRelayer() public {
        bytes32 orderId = keccak256("order-gasless");
        _gaslessSpend(weatherApi, ONE / 10, orderId);
        assertEq(token.balanceOf(weatherApi), ONE / 10);
        (bool paid,, uint256 amount,) = vault.paymentOf(agent, orderId);
        assertTrue(paid);
        assertEq(amount, ONE / 10);
    }

    function test_DepositWithPermit() public {
        uint256 amount = 3 * ONE;
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                owner,
                address(vault),
                amount,
                token.nonces(owner),
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);
        vm.prank(owner);
        vault.depositWithPermit(amount, deadline, v, r, s);
        assertEq(vault.vaultBalance(), 8 * ONE);
    }

    function test_MockTokenEip3009ReceiveWithAuthorization() public {
        // The starter-kit gasless pattern still works against our mock:
        // only the payee can pull, and the nonce is single-use.
        address buyer = vm.addr(0xB0B);
        token.mint(buyer, ONE);
        bytes32 nonce = keccak256("nonce-1");
        uint256 validAfter = block.timestamp - 1; // EIP-3009 validAfter is exclusive
        uint256 validBefore = block.timestamp + 1 hours;
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
                ),
                buyer,
                dataFeed,
                ONE / 5,
                validAfter,
                validBefore,
                nonce
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xB0B, digest);
        vm.prank(dataFeed);
        token.receiveWithAuthorization(buyer, dataFeed, ONE / 5, validAfter, validBefore, nonce, v, r, s);
        assertEq(token.balanceOf(dataFeed), ONE / 5);
    }

    // ---------------------------------------------------------------
    // Policy refusals (the demo's failure scenes)
    // ---------------------------------------------------------------

    function test_PerTxCapReverts() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.PerTxCapExceeded.selector, ONE, ONE / 2));
        vault.spend(dataFeed, ONE, keccak256("too-big"));
    }

    function test_DailyCapRevertsThenResetsNextDay() public {
        _gaslessSpend(dataFeed, ONE / 2, keccak256("d1"));
        _gaslessSpend(dataFeed, ONE / 2, keccak256("d2"));
        // Daily cap ($1) reached: the next payment must revert.
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) =
            _signSpend(agentKey, agent, dataFeed, ONE / 10, keccak256("d3"), validAfter, validBefore);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.DailyCapExceeded.selector, ONE / 10, 0));
        vault.spendWithAuthorization(agent, dataFeed, ONE / 10, keccak256("d3"), validAfter, validBefore, v, r, s);

        // Next UTC day the daily budget is available again (total cap still binds).
        vm.warp(block.timestamp + 1 days);
        vm.prank(owner);
        vault.setAllowance(agent, 2 * ONE, ONE / 2, ONE, uint64(block.timestamp + 1 days));
        // Note: re-grant preserves spentTotal ($1), so $1 of total remains.
        _gaslessSpend(dataFeed, ONE / 2, keccak256("d4"));
        assertEq(vault.remainingTotal(agent), ONE / 2);
    }

    function test_TotalCapReverts() public {
        _gaslessSpend(dataFeed, ONE / 2, keccak256("t1"));
        _gaslessSpend(dataFeed, ONE / 2, keccak256("t2"));
        vm.warp(block.timestamp + 1 days);
        vm.prank(owner);
        vault.setAllowance(agent, 2 * ONE, ONE / 2, ONE, uint64(block.timestamp + 1 days));
        _gaslessSpend(dataFeed, ONE / 2, keccak256("t3"));
        _gaslessSpend(dataFeed, ONE / 2, keccak256("t4"));
        // $2 total spent. Move to a fresh day so the daily cap no longer
        // binds first, then one more cent must revert on the total cap.
        vm.warp(block.timestamp + 1 days);
        vm.prank(owner);
        vault.setAllowance(agent, 2 * ONE, ONE / 2, ONE, uint64(block.timestamp + 1 days));
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) =
            _signSpend(agentKey, agent, dataFeed, 10_000, keccak256("t5"), validAfter, validBefore);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.TotalCapExceeded.selector, 10_000, 0));
        vault.spendWithAuthorization(agent, dataFeed, 10_000, keccak256("t5"), validAfter, validBefore, v, r, s);
    }

    function test_NonAllowlistedServiceReverts() public {
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.ServiceNotAllowed.selector, agent, stranger));
        vault.spend(stranger, ONE / 10, keccak256("off-list"));
    }

    function test_ExpiredAllowanceReverts() public {
        vm.warp(expiry);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.AllowanceExpired.selector, agent));
        vault.spend(dataFeed, ONE / 10, keccak256("late"));
    }

    function test_PausedAndRevokedRevert() public {
        vm.prank(owner);
        vault.setPaused(agent, true);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.AllowancePaused.selector, agent));
        vault.spend(dataFeed, ONE / 10, keccak256("paused"));

        vm.prank(owner);
        vault.setPaused(agent, false);
        vm.prank(owner);
        vault.revoke(agent);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.AllowanceMissing.selector, agent));
        vault.spend(dataFeed, ONE / 10, keccak256("revoked"));
    }

    function test_ReplayedOrderReverts() public {
        bytes32 orderId = keccak256("replay-me");
        _gaslessSpend(dataFeed, ONE / 10, orderId);
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signSpend(agentKey, agent, dataFeed, ONE / 10, orderId, validAfter, validBefore);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.OrderAlreadyUsed.selector, agent, orderId));
        vault.spendWithAuthorization(agent, dataFeed, ONE / 10, orderId, validAfter, validBefore, v, r, s);
    }

    // ---------------------------------------------------------------
    // Signature safety
    // ---------------------------------------------------------------

    function test_WrongSignerReverts() public {
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) =
            _signSpend(relayerKey, agent, dataFeed, ONE / 10, keccak256("forged"), validAfter, validBefore);
        vm.prank(relayer);
        vm.expectRevert(AgentAllowance.InvalidSignature.selector);
        vault.spendWithAuthorization(agent, dataFeed, ONE / 10, keccak256("forged"), validAfter, validBefore, v, r, s);
    }

    function test_TamperedAmountReverts() public {
        uint256 validAfter = block.timestamp;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) =
            _signSpend(agentKey, agent, dataFeed, ONE / 10, keccak256("tamper"), validAfter, validBefore);
        vm.prank(relayer);
        vm.expectRevert(AgentAllowance.InvalidSignature.selector);
        // Relayer tries to inflate $0.10 into $0.50.
        vault.spendWithAuthorization(agent, dataFeed, ONE / 2, keccak256("tamper"), validAfter, validBefore, v, r, s);
    }

    function test_ExpiredAndTooLongAndFutureSignaturesRevert() public {
        bytes32 orderId = keccak256("windows");
        (uint8 v1, bytes32 r1, bytes32 s1) =
            _signSpend(agentKey, agent, dataFeed, ONE / 10, orderId, block.timestamp - 2 hours, block.timestamp - 1 hours);
        vm.prank(relayer);
        vm.expectRevert(AgentAllowance.SignatureExpired.selector);
        vault.spendWithAuthorization(
            agent, dataFeed, ONE / 10, orderId, block.timestamp - 2 hours, block.timestamp - 1 hours, v1, r1, s1
        );

        (uint8 v2, bytes32 r2, bytes32 s2) =
            _signSpend(agentKey, agent, dataFeed, ONE / 10, orderId, block.timestamp, block.timestamp + 2 days);
        vm.prank(relayer);
        vm.expectRevert(AgentAllowance.SignatureWindowTooLong.selector);
        vault.spendWithAuthorization(
            agent, dataFeed, ONE / 10, orderId, block.timestamp, block.timestamp + 2 days, v2, r2, s2
        );

        (uint8 v3, bytes32 r3, bytes32 s3) =
            _signSpend(agentKey, agent, dataFeed, ONE / 10, orderId, block.timestamp + 1 hours, block.timestamp + 2 hours);
        vm.prank(relayer);
        vm.expectRevert(AgentAllowance.SignatureNotYetValid.selector);
        vault.spendWithAuthorization(
            agent, dataFeed, ONE / 10, orderId, block.timestamp + 1 hours, block.timestamp + 2 hours, v3, r3, s3
        );
    }

    // ---------------------------------------------------------------
    // Administration and accounting
    // ---------------------------------------------------------------

    function test_OnlyOwnerCanAdminister() public {
        vm.prank(stranger);
        vm.expectRevert(AgentAllowance.NotOwner.selector);
        vault.setAllowance(agent, ONE, ONE, ONE, expiry);
        vm.prank(stranger);
        vm.expectRevert(AgentAllowance.NotOwner.selector);
        vault.revoke(agent);
        vm.prank(stranger);
        vm.expectRevert(AgentAllowance.NotOwner.selector);
        vault.withdraw(ONE);
    }

    function test_InvalidCapsAndExpiryRevert() public {
        vm.startPrank(owner);
        vm.expectRevert(AgentAllowance.InvalidCaps.selector);
        vault.setAllowance(agent, ONE, 2 * ONE, ONE, expiry); // perTx > daily
        vm.expectRevert(AgentAllowance.InvalidExpiry.selector);
        vault.setAllowance(agent, ONE, ONE, ONE, uint64(block.timestamp));
        vm.stopPrank();
    }

    function test_RecapPreservesSpentCounters() public {
        _gaslessSpend(dataFeed, ONE / 2, keccak256("cap-1"));
        vm.warp(block.timestamp + 1 days); // fresh day: daily cap no longer binds first
        vm.prank(owner);
        vault.setAllowance(agent, ONE / 2, ONE / 2, ONE / 2, uint64(block.timestamp + 1 days)); // total now equals spent
        assertEq(vault.remainingTotal(agent), 0);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.TotalCapExceeded.selector, 10_000, 0));
        vault.spend(dataFeed, 10_000, keccak256("cap-2"));
    }

    function test_ServiceRemovalKeepsEnumerationCorrect() public {
        vm.prank(owner);
        vault.setServiceAllowed(agent, dataFeed, false);
        assertFalse(vault.isServiceAllowed(agent, dataFeed));
        address[] memory list = vault.servicesOf(agent);
        assertEq(list.length, 1);
        assertEq(list[0], weatherApi);
        vm.prank(owner);
        vault.setServiceAllowed(agent, dataFeed, true);
        assertEq(vault.servicesOf(agent).length, 2);
    }

    function test_WithdrawAndUnderfundedSpend() public {
        vm.prank(owner);
        vault.withdraw(5 * ONE);
        assertEq(token.balanceOf(owner), 100 * ONE);
        vm.prank(agent);
        vm.expectRevert(abi.encodeWithSelector(AgentAllowance.InsufficientVaultBalance.selector, ONE / 10, 0));
        vault.spend(dataFeed, ONE / 10, keccak256("empty-vault"));
    }

    function test_CanSpendExplainsRefusals() public view {
        (bool ok, string memory reason) = vault.canSpend(agent, dataFeed, ONE / 10, keccak256("x"));
        assertTrue(ok);
        assertEq(reason, "ok");
        (ok, reason) = vault.canSpend(agent, stranger, ONE / 10, keccak256("x"));
        assertFalse(ok);
        assertEq(reason, "service not on allowlist");
        (ok, reason) = vault.canSpend(agent, dataFeed, ONE, keccak256("x"));
        assertFalse(ok);
        assertEq(reason, "above per-transaction cap");
    }

    function testFuzz_SpendNeverExceedsCaps(uint256 amount) public {
        amount = bound(amount, 1, 10 * ONE);
        bytes32 orderId = keccak256(abi.encode("fuzz", amount));
        vm.prank(agent);
        try vault.spend(dataFeed, amount, orderId) {
            assertLe(amount, ONE / 2, "successful spend must respect per-tx cap");
            assertEq(token.balanceOf(dataFeed), amount);
        } catch {
            assertEq(token.balanceOf(dataFeed), 0, "reverted spend moves nothing");
        }
    }
}
