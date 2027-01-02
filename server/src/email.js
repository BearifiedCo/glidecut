import { safeLog } from "./log.js";

export function createEmailSender({ apiKey, from = "noreply@glidecut.app", fetchImpl = fetch } = {}) {
  if (!apiKey) throw new Error("EMAIL_API_KEY is required");
  return {
    async sendMagicLink(email, token) {
      try {
        const response = await fetchImpl("https://api.resend.com/emails", {
          method: "POST",
          headers: {
            authorization: `Bearer ${apiKey}`,
            "content-type": "application/json"
          },
          body: JSON.stringify({
            from,
            to: [email],
            subject: "Your GlideCut sign-in link",
            text: `Use this single-use token within 15 minutes: ${token}`
          })
        });
        if (!response.ok) {
          safeLog("magic_link_send_failed", { status: response.status });
          return false;
        }
        safeLog("magic_link_sent", {});
        return true;
      } catch {
        safeLog("magic_link_send_failed", {});
        return false;
      }
    }
  };
}

export function createMemoryEmailSender() {
  const sent = [];
  return {
    sent,
    async sendMagicLink(email, token) {
      sent.push({ email, token });
      return true;
    }
  };
}
