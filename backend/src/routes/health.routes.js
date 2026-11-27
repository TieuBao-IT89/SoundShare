import { Router } from "express";
import { createHealthController, getLiveness } from "../controllers/health.controller.js";

export const createHealthRouter = (checkDatabaseConnection) => {
  const router = Router();
  router.get("/live", getLiveness);
  router.get("/", createHealthController(checkDatabaseConnection));
  return router;
};
