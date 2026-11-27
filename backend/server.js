import "dotenv/config";
import { fileURLToPath } from "node:url";

import { createApp } from "./src/app.js";
import { pool, checkDatabaseConnection } from "./src/config/database.js";
import cloudinary from "./src/config/cloudinary.js";
import { createMediaRepository } from "./src/repositories/media.repository.js";
import { createCloudinaryStorage } from "./src/services/cloudinary-storage.service.js";
import { createUploadService } from "./src/services/upload.service.js";
import { createTrackRepository } from "./src/repositories/track.repository.js";
import { createTrackService } from "./src/services/track.service.js";
import { createCommunityRepository } from "./src/repositories/community.repository.js";
import { createCommunityService } from "./src/services/community.service.js";
import { createMediaCleanupService } from "./src/services/media-cleanup.service.js";
import { createSocialRepository } from "./src/repositories/social.repository.js";
import { createSocialService } from "./src/services/social.service.js";
import { createNotificationDelivery } from "./src/services/notification-delivery.service.js";
import { assertSchemaReady } from "./src/database/schema-readiness.js";
import { createLyricsRepository } from './src/repositories/lyrics.repository.js';
import { createLyricsService } from './src/services/lyrics.service.js';
import { createKeepAliveJob } from './src/config/cron.js';
import { startBackgroundJobs } from './src/config/background-jobs.js';

try {
  await assertSchemaReady(pool);
} catch (error) {
  console.error(error.message);
  await pool.end();
  process.exit(1);
}

const storage = createCloudinaryStorage(cloudinary);
const uploadService = createUploadService({
  repository: createMediaRepository(pool),
  storage,
});
const cleanupService = createMediaCleanupService({ pool, uploadService });
const notificationDelivery = createNotificationDelivery(
  createSocialRepository(pool),
);
const app = createApp({
  lyricsService: createLyricsService(createLyricsRepository(pool)),
  socialService: createSocialService({
    repository: createSocialRepository(pool),
    communityRepository: createCommunityRepository(pool),
    storage,
  }),
  checkDatabaseConnection,
  trustProxyHops: Number(process.env.TRUST_PROXY_HOPS || 0),
  uploadService,
  communityService: createCommunityService({
    repository: createCommunityRepository(pool),
    storage,
    cleanupService,
  }),
  trackService: createTrackService({
    repository: createTrackRepository(pool),
    storage,
    uploadService,
  }),
  webDirectory:
    process.env.SERVE_FLUTTER_WEB === "true"
      ? fileURLToPath(new URL("../build/web/", import.meta.url))
      : undefined,
});

const PORT = process.env.PORT || 3000;
const keepAliveJob = createKeepAliveJob();
let backgroundJobs;
const server = app.listen(PORT, "0.0.0.0", () => {
  console.log(`
====================================
       SoundShare Backend
====================================
Server: http://localhost:${PORT}
Liveness: http://localhost:${PORT}/api/v1/health/live
Environment: ${process.env.NODE_ENV || "development"}
====================================
  `);
  keepAliveJob.start();
  backgroundJobs = startBackgroundJobs({
    deliverNotifications: () => notificationDelivery.process({ batches: 5 }),
    cleanupMedia: () => cleanupService.process(),
  });
});
server.once("close", () => {
  keepAliveJob.stop();
  backgroundJobs?.stop();
});
