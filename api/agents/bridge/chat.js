export const config = { api: { bodyParser: false } };

import { handleAgentBridgeChat } from "../../../server/agent-bridge.js";

export default function handler(req, res) {
  return handleAgentBridgeChat(req, res);
}
