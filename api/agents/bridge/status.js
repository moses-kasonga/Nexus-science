import { handleAgentBridgeStatus } from "../../../server/agent-bridge.js";

export default function handler(req, res) {
  return handleAgentBridgeStatus(req, res);
}
