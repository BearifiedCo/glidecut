import { safeLog } from "./log.js";

export function createEmailSender({ apiKey, from = "noreply@glidecut.app", fetchImpl = fetch } = {}) {
  if (!apiKey) throw new Error("EMAIL_API_KEY is required");
  return {
    async sendMagicLink(email, token) {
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
      if (!response.ok) throw new Error("email_failed");
      safeLog("magic_link_sent", {});
    }
  };
}

export function createMemoryEmailSender() {
  const sent = [];
  return {
    sent,
    async sendMagicLink(email, token) {
      sent.push({ email, token });
    }
  };
}
