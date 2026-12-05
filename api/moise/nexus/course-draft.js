export const config = { api: { bodyParser: false } };

import { proxyMoise } from "../../../server/moise-proxy.js";

export default function handler(req, res) {
  return proxyMoise(req, res, "/nexus/course-draft", "POST");
}
