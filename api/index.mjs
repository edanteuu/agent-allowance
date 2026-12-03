// Vercel serverless entry for the Agent Allowance public demo.
// Env (set in Vercel dashboard): RPC_URL, CHAIN_ID, TOKEN, EXPLORER,
// SERVICE_DATAFEED, SERVICE_WEATHER, SERVICE_OFFLIST, VAULT, DEPLOY_BLOCK,
// AGENT_KEY, RELAYER_KEY (secrets). DEMO_OWNER/OWNER_KEY stay unset publicly.
import { handleRequest } from "../agent/server.mjs";

export const config = { api: { bodyParser: false } };

export default handleRequest;
