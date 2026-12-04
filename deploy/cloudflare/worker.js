import { Container } from "@cloudflare/containers";

const runtimeKeys = [
  "DATABASE_URL", "SECRET_KEY_BASE", "MIMI_STAGING_ORIGIN", "R2_ACCOUNT_ID", "S3_BUCKET", "AWS_ACCESS_KEY_ID",
  "AWS_SECRET_ACCESS_KEY", "ANTHROPIC_API_KEY", "RESEND_API_KEY", "RESEND_WEBHOOK_SECRET",
  "MIMI_PLATFORM_MODEL", "GEMINI_API_KEY", "SCREENING_GEMINI_MODEL", "REPLY_DOMAIN", "MIMI_MODERATION_EMAIL",
  "CLOUDFLARE_ACCOUNT_ID", "CLOUDFLARE_STREAM_API_TOKEN", "FCM_CREDENTIALS_B64", "FCM_PROJECT_ID",
  "SPOTIFY_CLIENT_ID", "SPOTIFY_CLIENT_SECRET", "SPOTIFY_REDIRECT_URI", "ZOOM_CLIENT_ID", "ZOOM_CLIENT_SECRET",
  "ZOOM_REDIRECT_URI", "ZOOM_WEBHOOK_SECRET", "GIPHY_API_KEY", "PEXELS_API_KEY", "GEOAPIFY_API_KEY",
  "FIRECRAWL_API_KEY", "SPORTSDB_API_KEY", "MEDIA_DIRECT", "MCP_OAUTH_CLIENTS", "MCP_OAUTH_REGISTRATION",
  "MCP_ALLOWED_ORIGINS", "MIMI_REVIEW_SAMPLE_EVERY", "POOL_SIZE", "BACKEND_URL", "FRONTEND_URL", "MIMI_MAIL_FROM", "MIMI_DATABASE_CA_FILE",
  "MIMI_DATABASE_TLS", "S3_ENDPOINT", "AWS_REGION", "AWS_SESSION_TOKEN", "GOOGLE_OAUTH_AUDIENCES",
  "APPLE_OAUTH_AUDIENCES", "ANDROID_PACKAGE_NAME", "ANDROID_SHA256_FINGERPRINTS", "APPLE_APP_ID",
  "FCM_CREDENTIALS_JSON", "LOGO_DEV_TOKEN", "CEREBRAS_API_KEY", "FINNHUB_API_KEY",
];

export class Mimi extends Container {
  defaultPort = 8080;
  sleepAfter = "1h";
  enableInternet = true;

  constructor(ctx, env) {
    super(ctx, env);
    // Only the runtime settings go into Phoenix. Management credentials stay with the operator.
    this.envVars = {
      ...Object.fromEntries(runtimeKeys.filter(key => env[key]).map(key => [key, env[key]])),
      PORT: "4000",
      ERL_FLAGS: "+S 2:2 +SDcpu 1 +SDio 2",
    };
    // Cloudflare supplies envVars on container start. An already-running VM
    // can survive a Worker deployment and keep the previous credentials.
    ctx.blockConcurrencyWhile(async () => {
      const settings = new TextEncoder().encode(JSON.stringify(this.envVars));
      const digest = await crypto.subtle.digest("SHA-256", settings);
      const fingerprint = btoa(String.fromCharCode(...new Uint8Array(digest)));
      const storageKey = "mimi-runtime-fingerprint";
      if (await ctx.storage.get(storageKey) === fingerprint) return;
      if (ctx.container.running) await this.destroy();
      await ctx.storage.put(storageKey, fingerprint);
    });
  }

  async fetch(request) {
    const port = this.envVars.BACKEND_URL !== this.envVars.FRONTEND_URL && new URL(request.url).host === new URL(this.envVars.BACKEND_URL).host ? 4000 : 8080;
    return this.containerFetch(request, port);
  }
}

export { default } from "./edge.js";
