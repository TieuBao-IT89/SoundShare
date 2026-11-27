// Keep the existing delivery/cleanup schedule unless explicitly disabled.
// Free previews disable it so an idle server does not keep Neon compute awake.
export const startBackgroundJobs = ({
  env = process.env,
  deliverNotifications,
  cleanupMedia,
  schedule = setInterval,
  unschedule = clearInterval,
  logger = console,
}) => {
  if (env.BACKGROUND_JOBS_ENABLED === "false") return { stop() {} };

  let stopped = false;
  const run = (action, code) => {
    let running = false;
    return async () => {
      if (stopped || running) return;
      running = true;
      try {
        await action();
      } catch {
        logger.warn(JSON.stringify({ code }));
      } finally {
        running = false;
      }
    };
  };
  const deliver = run(deliverNotifications, "NOTIFICATION_DELIVERY_PENDING");
  const cleanup = run(cleanupMedia, "MEDIA_CLEANUP_PENDING");
  const timers = [schedule(deliver, 15000), schedule(cleanup, 60000)];
  for (const timer of timers) timer.unref?.();
  void deliver();
  return {
    stop() {
      if (stopped) return;
      stopped = true;
      for (const timer of timers) unschedule(timer);
    },
  };
};
