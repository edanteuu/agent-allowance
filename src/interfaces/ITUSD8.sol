// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Minimal tUSD8 interface (Aevum testnet stablecoin, 6 decimals).
/// @notice The real tUSD8 at 0x456569838f1d43009A91ebA4263147Afd7233483 is
/// USDC-style: ERC-20 + EIP-2612 permit + EIP-3009 signed transfers.
/// This interface covers exactly what AgentAllowance needs.
interface ITUSD8 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function decimals() external view returns (uint8);

    /// @notice EIP-2612 permit (domain name "tUSD8", version "2").
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    /// @notice EIP-3009: pull funds with a signed authorization. Only the
    /// payee (msg.sender == to) can submit, so signatures cannot be
    /// front-run into a plain transfer.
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
