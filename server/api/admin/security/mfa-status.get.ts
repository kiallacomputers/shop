import { getAdminSupabase, requireSuperAdmin } from "~~/server/utils/adminAuth";
import { enforceRateLimit } from "~~/server/utils/rateLimit";
export default defineEventHandler(async event => {
  setHeader(event, "Cache-Control", "no-store");
  const actor = await requireSuperAdmin(event);
  await enforceRateLimit(event, { bucket: "auth-mfa-admin-status", identity: actor.id || actor.sub, max: 30, windowSeconds: 900 });
  const userId = getQuery(event).userId;
  if (typeof userId !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(userId)) throw createError({ statusCode: 400, statusMessage: "Valid user ID required" });
  const db = getAdminSupabase();
  const { data: target, error: targetError } = await db.auth.admin.getUserById(userId);
  if (targetError || !target.user) throw createError({ statusCode: 404, statusMessage: "User not found" });
  const { data, error } = await db.auth.admin.mfa.listFactors({ userId });
  if (error) throw createError({ statusCode: 503, statusMessage: "Unable to retrieve MFA status" });
  return { userId, email: target.user.email, enabled: data.factors.some(f => f.status === "verified"), self: userId.toLowerCase() === String(actor.id || actor.sub).toLowerCase() };
});
