import express from "express";
import cors from "cors";
import helmet from "helmet";
import morgan from "morgan";
import { clerkMiddleware } from "@clerk/express";

import { createHealthRouter } from "./routes/health.routes.js";
import { createAuthRouter } from "./routes/auth.routes.js";
import { createUploadRouter } from "./routes/upload.routes.js";
import { createTrackRouter } from "./routes/track.routes.js";
import { createRequireClerkAuth } from "./middleware/clerk-auth.middleware.js";
import { getClerkOptions } from "./config/clerk.js";
import { requestContext } from "./middleware/request-context.middleware.js";
import { createRateLimit } from "./middleware/upload-limits.middleware.js";
import { HttpError } from "./utils/http-error.js";
import { notFoundHandler } from "./middleware/not-found.middleware.js";
import { errorHandler } from "./middleware/error.middleware.js";
import { createCommunityRouter } from './routes/community.routes.js';
import { createSocialRouter } from './routes/social.routes.js';
import { createLyricsRouter } from './routes/lyrics.routes.js';

export const createApp = ({ uploadService, trackService, communityService, socialService, lyricsService, checkDatabaseConnection, clerkOptions = getClerkOptions(), logging = true, uploadRateLimit, webDirectory, trustProxyHops = 0 } = {}) => {
  const app = express();
  if (!Number.isInteger(trustProxyHops) || trustProxyHops < 0 || trustProxyHops > 2) {
    throw new Error("TRUST_PROXY_HOPS must be an integer between 0 and 2.");
  }
  app.set("trust proxy", trustProxyHops);
  app.disable("x-powered-by");
  app.use(requestContext);
  const clerkOrigin = new URL(clerkOptions.issuer).origin;
  app.use(helmet(webDirectory ? {
    crossOriginOpenerPolicy: { policy: "same-origin-allow-popups" },
    contentSecurityPolicy: { directives: {
      defaultSrc: ["'self'"], scriptSrc: ["'self'", "'wasm-unsafe-eval'", clerkOrigin, "https://cdn.jsdelivr.net", "https://challenges.cloudflare.com", "https://*.protect.clerk.com", "https://github.com", "https://release-assets.githubusercontent.com"],
      connectSrc: ["'self'", clerkOrigin, "https://*.protect.clerk.com:*", "https://api.cloudinary.com", "https://res.cloudinary.com"],
      imgSrc: ["'self'", "data:", "blob:", clerkOrigin, "https://img.clerk.com", "https://res.cloudinary.com", "https://api.cloudinary.com"],
      mediaSrc: ["'self'", "blob:", "https://api.cloudinary.com", "https://res.cloudinary.com"],
      styleSrc: ["'self'", "'unsafe-inline'"], fontSrc: ["'self'", "data:"],
      workerSrc: ["'self'", "blob:"], frameSrc: [clerkOrigin, "https://challenges.cloudflare.com", "https://*.protect.clerk.com"],
      upgradeInsecureRequests: process.env.NODE_ENV === "production" ? [] : null,
    } },
  } : undefined));
  app.use(cors({ exposedHeaders: ["X-Request-Id", "Retry-After"] }));
  if (logging) {
    // Route templates exclude query strings, user IDs, filenames and signed URLs.
    app.use(morgan((tokens, req, res) => JSON.stringify({
      requestId: req.requestId, method: req.method, route: req.route?.path || "unmatched",
      status: res.statusCode, durationMs: tokens["response-time"](req, res),
    })));
  }
  app.use("/api/v1/health", createHealthRouter(checkDatabaseConnection));

  // The API guard checks azp on verified claims and handles originless native Bearer requests.
  const authenticate = clerkMiddleware({ ...clerkOptions, authorizedParties: undefined });
  const requireAuth = createRequireClerkAuth({ ...clerkOptions, onReject: logging
    ? (reason, requestId) => console.warn(JSON.stringify({ event: "AUTH_REJECTED", reason, requestId })) : undefined });
  app.use("/api/v1", createRateLimit({ limit: 600, key: (req) => req.ip }));
  app.use("/api/v1", (req, res, next) => {
    // APIs accept Bearer tokens only and do not use cookie handshake redirects.
    if (!req.get("authorization")) return next();
    const authorization = req.get("authorization");
    if (authorization.length > 8192 || !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/i.test(authorization)) {
      return next(new HttpError(401, "UNAUTHORIZED", "A valid Clerk Bearer session token is required."));
    }
    authenticate(req, res, (error) => next(error
      ? new HttpError(401, "UNAUTHORIZED", "A valid Clerk Bearer session token is required.")
      : undefined));
  });
  app.use(express.json({ limit: "1mb" }));
  if (lyricsService) app.use('/api/v1/songs/:songId/lyrics', createLyricsRouter({ service: lyricsService, requireAuth }));
  if (socialService) app.use('/api/v1', createSocialRouter({service:socialService,requireAuth}));
  if (communityService) app.use('/api/v1',createCommunityRouter({service:communityService,requireAuth}));
  if (trackService) {
    app.get("/api/v1/auth/me", requireAuth, async (req, res) => {
      res.set("Cache-Control", "no-store");
      res.json({ success: true, data: await trackService.currentUser(req.clerkUserId) });
    });
    app.use("/api/v1/songs", createTrackRouter({ service: trackService, requireAuth }));
  }
  app.use("/api/v1/auth", createAuthRouter(requireAuth));
  app.use("/api/v1/uploads", createUploadRouter({ service: uploadService, requireAuth, rateLimit: uploadRateLimit }));
  if (webDirectory) app.use(express.static(webDirectory));
  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
};
