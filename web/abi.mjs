// Minimal AgentAllowance ABI shared by the dashboard, the demo agent and
// the relayer. Full ABI: out/AgentAllowance.sol/AgentAllowance.json after
// `forge build`.
export const vaultAbi = [
  { type: "function", name: "owner", stateMutability: "view", inputs: [], outputs: [{ type: "address" }] },
  { type: "function", name: "vaultBalance", stateMutability: "view", inputs: [], outputs: [{ type: "uint256" }] },
  {
    type: "function", name: "getAllowance", stateMutability: "view",
    inputs: [{ name: "agent", type: "address" }],
    outputs: [{ type: "tuple", components: [
      { name: "totalCap", type: "uint256" }, { name: "perTxCap", type: "uint256" },
      { name: "dailyCap", type: "uint256" }, { name: "expiry", type: "uint64" },
      { name: "spentTotal", type: "uint256" }, { name: "spentToday", type: "uint256" },
      { name: "dayIndex", type: "uint64" }, { name: "active", type: "bool" },
      { name: "paused", type: "bool" },
    ] }],
  },
  { type: "function", name: "remainingTotal", stateMutability: "view", inputs: [{ name: "agent", type: "address" }], outputs: [{ type: "uint256" }] },
  { type: "function", name: "remainingToday", stateMutability: "view", inputs: [{ name: "agent", type: "address" }], outputs: [{ type: "uint256" }] },
  { type: "function", name: "servicesOf", stateMutability: "view", inputs: [{ name: "agent", type: "address" }], outputs: [{ type: "address[]" }] },
  { type: "function", name: "isServiceAllowed", stateMutability: "view", inputs: [{ name: "agent", type: "address" }, { name: "service", type: "address" }], outputs: [{ type: "bool" }] },
  {
    type: "function", name: "canSpend", stateMutability: "view",
    inputs: [{ name: "agent", type: "address" }, { name: "service", type: "address" }, { name: "amount", type: "uint256" }, { name: "orderId", type: "bytes32" }],
    outputs: [{ name: "ok", type: "bool" }, { name: "reason", type: "string" }],
  },
  {
    type: "function", name: "paymentOf", stateMutability: "view",
    inputs: [{ name: "agent", type: "address" }, { name: "orderId", type: "bytes32" }],
    outputs: [{ name: "paid", type: "bool" }, { name: "service", type: "address" }, { name: "amount", type: "uint256" }, { name: "timestamp", type: "uint256" }],
  },
  {
    type: "function", name: "spendWithAuthorization", stateMutability: "nonpayable",
    inputs: [
      { name: "agent", type: "address" }, { name: "service", type: "address" },
      { name: "amount", type: "uint256" }, { name: "orderId", type: "bytes32" },
      { name: "validAfter", type: "uint256" }, { name: "validBefore", type: "uint256" },
      { name: "v", type: "uint8" }, { name: "r", type: "bytes32" }, { name: "s", type: "bytes32" },
    ], outputs: [],
  },
  {
    type: "function", name: "setAllowance", stateMutability: "nonpayable",
    inputs: [{ name: "agent", type: "address" }, { name: "totalCap", type: "uint256" }, { name: "perTxCap", type: "uint256" }, { name: "dailyCap", type: "uint256" }, { name: "expiry", type: "uint64" }],
    outputs: [],
  },
  { type: "function", name: "setServiceAllowed", stateMutability: "nonpayable", inputs: [{ name: "agent", type: "address" }, { name: "service", type: "address" }, { name: "allowed", type: "bool" }], outputs: [] },
  { type: "function", name: "setPaused", stateMutability: "nonpayable", inputs: [{ name: "agent", type: "address" }, { name: "paused", type: "bool" }], outputs: [] },
  { type: "function", name: "revoke", stateMutability: "nonpayable", inputs: [{ name: "agent", type: "address" }], outputs: [] },
  { type: "function", name: "deposit", stateMutability: "nonpayable", inputs: [{ name: "amount", type: "uint256" }], outputs: [] },
  { type: "function", name: "withdraw", stateMutability: "nonpayable", inputs: [{ name: "amount", type: "uint256" }], outputs: [] },
  {
    type: "event", name: "Receipt",
    inputs: [
      { name: "orderId", type: "bytes32", indexed: true }, { name: "agent", type: "address", indexed: true },
      { name: "service", type: "address", indexed: true }, { name: "amount", type: "uint256" },
      { name: "spentTotal", type: "uint256" }, { name: "spentToday", type: "uint256" }, { name: "timestamp", type: "uint256" },
    ],
  },
];

export const tokenAbi = [
  { type: "function", name: "balanceOf", stateMutability: "view", inputs: [{ name: "account", type: "address" }], outputs: [{ type: "uint256" }] },
  { type: "function", name: "approve", stateMutability: "nonpayable", inputs: [{ name: "spender", type: "address" }, { name: "amount", type: "uint256" }], outputs: [{ type: "bool" }] },
  { type: "function", name: "decimals", stateMutability: "view", inputs: [], outputs: [{ type: "uint8" }] },
];

export const spendTypes = {
  Spend: [
    { name: "agent", type: "address" },
    { name: "service", type: "address" },
    { name: "amount", type: "uint256" },
    { name: "orderId", type: "bytes32" },
    { name: "validAfter", type: "uint256" },
    { name: "validBefore", type: "uint256" },
  ],
};

export function spendDomain(chainId, vault) {
  return { name: "AgentAllowance", version: "1", chainId, verifyingContract: vault };
}
