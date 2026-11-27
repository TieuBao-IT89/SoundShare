// Liveness is safe for frequent infrastructure probes: no external I/O.
export const getLiveness = (req, res) => {
  res.set("Cache-Control", "no-store");
  return res.status(200).json({
    success: true,
    data: { status: "alive", service: "soundshare-backend" },
  });
};

export const createHealthController = (checkDatabaseConnection) => async (req, res) => {
  res.set("Cache-Control", "no-store");
  try {
    const database = await checkDatabaseConnection();

    return res.status(200).json({
      success: true,
      message: "SoundShare Backend is running",
      data: {
        status: "healthy",
        service: "soundshare-backend",
        database: {
          status: "connected",
          name: database.database_name,
          checkedAt: database.current_time,
        },
        uptime: process.uptime(),
      },
    });
  } catch (error) {
    console.error(JSON.stringify({ requestId: req.requestId, code: "HEALTH_DATABASE_UNAVAILABLE" }));

    return res.status(503).json({
      success: false,
      message: "SoundShare Backend is running, but database is unavailable",
      data: {
        status: "unhealthy",
        database: {
          status: "disconnected",
        },
      },
    });
  }
};
