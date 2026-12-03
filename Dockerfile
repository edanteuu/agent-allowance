# Hugging Face Spaces (Docker) fallback for the Agent Allowance public demo.
# HF Spaces route port 7860; secrets (AGENT_KEY, RELAYER_KEY) are set in the
# Space settings, never committed. DEMO_OWNER stays unset (public instance).
FROM node:22-alpine
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev
COPY agent ./agent
COPY web ./web
ENV PORT=7860 \
    RPC_URL=https://rpc-test.qday.info \
    CHAIN_ID=44005 \
    TOKEN=0x456569838f1d43009A91ebA4263147Afd7233483 \
    EXPLORER=https://explorer-test.qday.info \
    SERVICE_DATAFEED=0x858e20985464eB41Dc6E4b438FE1Df932447CB20 \
    SERVICE_WEATHER=0x0196F060fB6cAe7334B5A9287B97875Ef0f025C9 \
    SERVICE_OFFLIST=0x59628749E19D744910606c39cd04861Dc0eF54dd \
    VAULT=0x4c32f91960bc22f89a9aaaa881358fbe7c8ccb65 \
    DEPLOY_BLOCK=4680609
EXPOSE 7860
CMD ["node", "agent/server.mjs"]
