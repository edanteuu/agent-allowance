// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ITUSD8} from "./interfaces/ITUSD8.sol";

/// @title AgentAllowance — a capped spending wallet for an AI agent
/// @notice A human owner funds this vault with tUSD8 and grants an AI agent
/// a bounded allowance: a total cap, a per-transaction cap, a daily cap, an
/// expiry, and an allowlist of services the agent may pay. The agent pays
/// per request (x402-style) either directly or gaslessly — the agent signs
/// an EIP-712 Spend authorization off-chain and any relayer submits it, so
/// the agent never needs gas tokens. Every payment writes a verifiable
/// on-chain receipt keyed by (agent, orderId).
///
/// Safety model (least privilege by construction):
/// - The agent can never move funds anywhere except to allowlisted
///   services, never above any cap, never after expiry, never while
///   paused or revoked. All checks live in this contract, not in a server.
/// - Amounts are bound exactly: a signed authorization names the service,
///   the exact amount and one orderId, and each orderId can be spent once.
///   There is no "pay 1 wei to mark an order paid" hole: the receipt
///   stores the exact amount and the service must compare it.
/// - Signatures are EIP-712 typed data with a validity window of at most
///   one day, malleability-checked (low-s only).
/// - The owner can pause, revoke, re-cap or withdraw at any time. The
///   owner is the only privileged role; the agent holds no admin rights.
///
/// Honest limits (also in the README): account abstraction / paymasters
/// are not officially supported on Aevum testnet for this challenge, so
/// budgets, sessions and expiry are enforced here in-contract and gas is
/// abstracted with a relayer instead. Agent name-to-address mapping is
/// kept in this contract because QDay's ERC-8004 registry is still in
/// internal testing.
contract AgentAllowance {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    struct Allowance {
        uint256 totalCap; // max tUSD8 the agent may ever spend under this grant
        uint256 perTxCap; // max tUSD8 per single payment
        uint256 dailyCap; // max tUSD8 per UTC day
        uint64 expiry; // unix seconds; spends at/after this revert
        uint256 spentTotal; // cumulative spent under this grant
        uint256 spentToday; // spent in the current UTC day bucket
        uint64 dayIndex; // block.timestamp / 86400 of spentToday
        bool active; // false until granted, and after revoke
        bool paused; // owner kill-switch without revoking
    }

    struct ReceiptData {
        address service;
        uint256 amount;
        uint64 timestamp;
        bool paid;
    }

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    error NotOwner();
    error ZeroAddress();
    error ZeroAmount();
    error InvalidCaps();
    error InvalidExpiry();
    error AllowanceMissing(address agent);
    error AllowancePaused(address agent);
    error AllowanceExpired(address agent);
    error ServiceNotAllowed(address agent, address service);
    error PerTxCapExceeded(uint256 amount, uint256 cap);
    error DailyCapExceeded(uint256 amount, uint256 remainingToday);
    error TotalCapExceeded(uint256 amount, uint256 remainingTotal);
    error InsufficientVaultBalance(uint256 amount, uint256 balance);
    error OrderAlreadyUsed(address agent, bytes32 orderId);
    error SignatureNotYetValid();
    error SignatureExpired();
    error SignatureWindowTooLong();
    error InvalidSignature();
    error Reentrant();
    error TransferFailed();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    event Deposited(address indexed owner, uint256 amount, uint256 vaultBalance);
    event Withdrawn(address indexed owner, uint256 amount, uint256 vaultBalance);
    event AllowanceSet(
        address indexed agent, uint256 totalCap, uint256 perTxCap, uint256 dailyCap, uint64 expiry
    );
    event ServiceAllowed(address indexed agent, address indexed service, bool allowed);
    event AllowanceRevoked(address indexed agent);
    event AllowancePausedSet(address indexed agent, bool paused);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /// @notice The verifiable receipt. `paymentOf(agent, orderId)` returns
    /// the same data, so a service can verify a payment without trusting
    /// the agent or the relayer.
    event Receipt(
        bytes32 indexed orderId,
        address indexed agent,
        address indexed service,
        uint256 amount,
        uint256 spentTotal,
        uint256 spentToday,
        uint256 timestamp
    );

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------

    ITUSD8 public immutable token;
    address public owner;

    mapping(address agent => Allowance) private _allowances;
    mapping(address agent => mapping(address service => bool)) private _allowed;
    mapping(address agent => address[]) private _serviceList;
    mapping(address agent => mapping(address service => uint256 indexPlusOne)) private _serviceIndex;
    mapping(bytes32 receiptKey => ReceiptData) private _receipts;

    uint256 private _guard = 1;

    // EIP-712
    bytes32 private constant _SPEND_TYPEHASH = keccak256(
        "Spend(address agent,address service,uint256 amount,bytes32 orderId,uint256 validAfter,uint256 validBefore)"
    );
    bytes32 private constant _DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private immutable _domainSeparator;
    uint256 private immutable _cachedChainId;

    /// @notice Max lifetime of a signed Spend authorization (1 day).
    uint256 public constant MAX_SIGNATURE_WINDOW = 1 days;

    // ------------------------------------------------------------------
    // Setup
    // ------------------------------------------------------------------

    constructor(address token_, address owner_) {
        if (token_ == address(0) || owner_ == address(0)) revert ZeroAddress();
        token = ITUSD8(token_);
        owner = owner_;
        _cachedChainId = block.chainid;
        _domainSeparator = _buildDomainSeparator(block.chainid);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier nonReentrant() {
        if (_guard != 1) revert Reentrant();
        _guard = 2;
        _;
        _guard = 1;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    // ------------------------------------------------------------------
    // Owner funding
    // ------------------------------------------------------------------

    /// @notice Fund the vault. Requires a prior tUSD8 approve.
    function deposit(uint256 amount) external onlyOwner nonReentrant {
        _deposit(amount);
    }

    /// @notice Fund the vault in one transaction using an EIP-2612 permit
    /// signature from the owner (no separate approve transaction).
    function depositWithPermit(uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        external
        onlyOwner
        nonReentrant
    {
        // Permit may already have been consumed by a front-runner; the
        // deposit itself is what matters, so ignore a permit failure and
        // let transferFrom enforce the allowance.
        try token.permit(owner, address(this), amount, deadline, v, r, s) {} catch {}
        _deposit(amount);
    }

    function _deposit(uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(owner, address(this), amount)) revert TransferFailed();
        emit Deposited(owner, amount, token.balanceOf(address(this)));
    }

    /// @notice Withdraw unspent funds back to the owner. Revoking first is
    /// recommended so the agent cannot spend during the withdrawal.
    function withdraw(uint256 amount) external onlyOwner nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = token.balanceOf(address(this));
        if (amount > balance) revert InsufficientVaultBalance(amount, balance);
        if (!token.transfer(owner, amount)) revert TransferFailed();
        emit Withdrawn(owner, amount, token.balanceOf(address(this)));
    }

    function vaultBalance() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    // ------------------------------------------------------------------
    // Allowance administration (owner only)
    // ------------------------------------------------------------------

    /// @notice Grant or re-cap an agent's allowance. Caps must satisfy
    /// 0 < perTxCap <= dailyCap <= totalCap and expiry must be in the
    /// future. Re-capping preserves spent counters, so lowering a cap can
    /// never reset what the agent already spent.
    function setAllowance(address agent, uint256 totalCap, uint256 perTxCap, uint256 dailyCap, uint64 expiry)
        external
        onlyOwner
    {
        if (agent == address(0)) revert ZeroAddress();
        if (perTxCap == 0 || perTxCap > dailyCap || dailyCap > totalCap) revert InvalidCaps();
        if (expiry <= block.timestamp) revert InvalidExpiry();
        Allowance storage a = _allowances[agent];
        a.totalCap = totalCap;
        a.perTxCap = perTxCap;
        a.dailyCap = dailyCap;
        a.expiry = expiry;
        a.active = true;
        a.paused = false;
        emit AllowanceSet(agent, totalCap, perTxCap, dailyCap, expiry);
    }

    /// @notice Add or remove a service from an agent's allowlist.
    function setServiceAllowed(address agent, address service, bool allowed) external onlyOwner {
        if (agent == address(0) || service == address(0)) revert ZeroAddress();
        bool current = _allowed[agent][service];
        if (allowed && !current) {
            _allowed[agent][service] = true;
            _serviceList[agent].push(service);
            _serviceIndex[agent][service] = _serviceList[agent].length; // index + 1
        } else if (!allowed && current) {
            _allowed[agent][service] = false;
            uint256 idx = _serviceIndex[agent][service] - 1;
            uint256 last = _serviceList[agent].length - 1;
            if (idx != last) {
                address moved = _serviceList[agent][last];
                _serviceList[agent][idx] = moved;
                _serviceIndex[agent][moved] = idx + 1;
            }
            _serviceList[agent].pop();
            delete _serviceIndex[agent][service];
        }
        emit ServiceAllowed(agent, service, allowed);
    }

    /// @notice Revoke an allowance entirely. The agent can no longer spend;
    /// existing receipts stay verifiable forever.
    function revoke(address agent) external onlyOwner {
        _allowances[agent].active = false;
        emit AllowanceRevoked(agent);
    }

    /// @notice Pause or resume an allowance without revoking it.
    function setPaused(address agent, bool paused) external onlyOwner {
        _allowances[agent].paused = paused;
        emit AllowancePausedSet(agent, paused);
    }

    // ------------------------------------------------------------------
    // Spending
    // ------------------------------------------------------------------

    /// @notice Pay a service directly. The agent (msg.sender) pays gas.
    /// Prefer spendWithAuthorization for the gasless agent flow.
    function spend(address service, uint256 amount, bytes32 orderId) external nonReentrant {
        _spend(msg.sender, service, amount, orderId);
    }

    /// @notice Gasless payment: the agent signed a Spend authorization
    /// off-chain; anyone (typically a relayer) submits it and pays gas.
    /// The signature binds agent, service, exact amount, one orderId and a
    /// validity window of at most one day.
    function spendWithAuthorization(
        address agent,
        address service,
        uint256 amount,
        bytes32 orderId,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        if (block.timestamp < validAfter) revert SignatureNotYetValid();
        if (block.timestamp >= validBefore) revert SignatureExpired();
        if (validBefore - validAfter > MAX_SIGNATURE_WINDOW) revert SignatureWindowTooLong();
        address signer = _recoverSpendSigner(agent, service, amount, orderId, validAfter, validBefore, v, r, s);
        if (signer != agent) revert InvalidSignature();
        _spend(agent, service, amount, orderId);
    }

    function _spend(address agent, address service, uint256 amount, bytes32 orderId) internal {
        if (service == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        Allowance storage a = _allowances[agent];
        if (!a.active) revert AllowanceMissing(agent);
        if (a.paused) revert AllowancePaused(agent);
        if (block.timestamp >= a.expiry) revert AllowanceExpired(agent);
        if (!_allowed[agent][service]) revert ServiceNotAllowed(agent, service);
        if (amount > a.perTxCap) revert PerTxCapExceeded(amount, a.perTxCap);

        uint64 today = uint64(block.timestamp / 1 days);
        uint256 spentToday = (today == a.dayIndex) ? a.spentToday : 0;
        if (amount > a.dailyCap - spentToday) {
            revert DailyCapExceeded(amount, a.dailyCap - spentToday);
        }
        if (amount > a.totalCap - a.spentTotal) {
            revert TotalCapExceeded(amount, a.totalCap - a.spentTotal);
        }

        bytes32 key = receiptKey(agent, orderId);
        if (_receipts[key].paid) revert OrderAlreadyUsed(agent, orderId);

        uint256 balance = token.balanceOf(address(this));
        if (amount > balance) revert InsufficientVaultBalance(amount, balance);

        // Effects before interaction.
        a.spentTotal += amount;
        a.spentToday = spentToday + amount;
        a.dayIndex = today;
        _receipts[key] = ReceiptData({service: service, amount: amount, timestamp: uint64(block.timestamp), paid: true});

        if (!token.transfer(service, amount)) revert TransferFailed();
        emit Receipt(orderId, agent, service, amount, a.spentTotal, a.spentToday, block.timestamp);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function receiptKey(address agent, bytes32 orderId) public pure returns (bytes32) {
        return keccak256(abi.encode(agent, orderId));
    }

    /// @notice Verifiable receipt lookup for services and judges.
    function paymentOf(address agent, bytes32 orderId)
        external
        view
        returns (bool paid, address service, uint256 amount, uint256 timestamp)
    {
        ReceiptData memory r = _receipts[receiptKey(agent, orderId)];
        return (r.paid, r.service, r.amount, r.timestamp);
    }

    function getAllowance(address agent) external view returns (Allowance memory) {
        return _allowances[agent];
    }

    function isServiceAllowed(address agent, address service) external view returns (bool) {
        return _allowed[agent][service];
    }

    function servicesOf(address agent) external view returns (address[] memory) {
        return _serviceList[agent];
    }

    function remainingTotal(address agent) external view returns (uint256) {
        Allowance memory a = _allowances[agent];
        if (!a.active) return 0;
        return a.totalCap - a.spentTotal;
    }

    function remainingToday(address agent) external view returns (uint256) {
        Allowance memory a = _allowances[agent];
        if (!a.active) return 0;
        uint64 today = uint64(block.timestamp / 1 days);
        uint256 spentToday = (today == a.dayIndex) ? a.spentToday : 0;
        return a.dailyCap - spentToday;
    }

    /// @notice True if this exact payment would currently succeed on
    /// policy grounds (signature and balance aside). The dashboard and the
    /// agent use it to explain a refusal before submitting.
    function canSpend(address agent, address service, uint256 amount, bytes32 orderId)
        external
        view
        returns (bool ok, string memory reason)
    {
        Allowance memory a = _allowances[agent];
        if (amount == 0) return (false, "amount is zero");
        if (!a.active) return (false, "allowance revoked or never granted");
        if (a.paused) return (false, "allowance paused by owner");
        if (block.timestamp >= a.expiry) return (false, "allowance expired");
        if (!_allowed[agent][service]) return (false, "service not on allowlist");
        if (amount > a.perTxCap) return (false, "above per-transaction cap");
        uint64 today = uint64(block.timestamp / 1 days);
        uint256 spentToday = (today == a.dayIndex) ? a.spentToday : 0;
        if (amount > a.dailyCap - spentToday) return (false, "above daily cap");
        if (amount > a.totalCap - a.spentTotal) return (false, "above total cap");
        if (_receipts[receiptKey(agent, orderId)].paid) return (false, "order already paid");
        if (amount > token.balanceOf(address(this))) return (false, "vault underfunded");
        return (true, "ok");
    }

    // ------------------------------------------------------------------
    // EIP-712
    // ------------------------------------------------------------------

    function domainSeparator() public view returns (bytes32) {
        if (block.chainid == _cachedChainId) return _domainSeparator;
        return _buildDomainSeparator(block.chainid);
    }

    function _buildDomainSeparator(uint256 chainId) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                _DOMAIN_TYPEHASH,
                keccak256(bytes("AgentAllowance")),
                keccak256(bytes("1")),
                chainId,
                address(this)
            )
        );
    }

    /// @notice The exact digest an agent signs for a gasless spend.
    function spendDigest(
        address agent,
        address service,
        uint256 amount,
        bytes32 orderId,
        uint256 validAfter,
        uint256 validBefore
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(_SPEND_TYPEHASH, agent, service, amount, orderId, validAfter, validBefore));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }

    function _recoverSpendSigner(
        address agent,
        address service,
        uint256 amount,
        bytes32 orderId,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) internal view returns (address) {
        // Reject malleable signatures: s must be in the lower half order.
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert InvalidSignature();
        }
        if (v != 27 && v != 28) revert InvalidSignature();
        address signer = ecrecover(spendDigest(agent, service, amount, orderId, validAfter, validBefore), v, r, s);
        if (signer == address(0)) revert InvalidSignature();
        return signer;
    }
}
