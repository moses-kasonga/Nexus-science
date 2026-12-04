import { supabase } from "./supabase";
import type { Role } from "./auth";
import { message } from "./adminMessages";

/** Convertit une erreur Supabase en message lisible (les messages des fonctions de la base sont déjà en français). */
function fail(error: { message: string } | null, fallback: string): never {
  const detail = error?.message && /[àâçéèêëîïôûùüœ]|Réservé|déjà|introuvable|invalide/i.test(error.message) ? error.message : "";
  throw new Error(detail ? `${fallback} (${detail})` : fallback);
}

export type AdminSchedule = { id: string; start_date: string; end_date: string; status: "scheduled" | "published" | "cancelled" };
export type AdminCourse = { id: string; name: string; category: string; subcategory: string | null; discipline_slug: string | null; subdiscipline_slug: string | null; description: string | null; published: boolean; archived_at: string | null; archive_reason: string | null; published_before_archive: boolean | null; course_schedules: AdminSchedule[]; course_teachers: { teacher_id: string }[] };
export type PersonRow = { id: string; first_name: string | null; last_name: string | null; email: string | null; role: Role; created_at?: string };
export type EnrollmentRow = { id: string; student_id: string; status: "active" | "revoked"; created_at: string };
export type InvitationRow = { id: string; email: string; expires_at: string; used_at: string | null; revoked_at: string | null; created_at: string };
export type ApplicationRow = { id: string; user_id: string; specialty: string | null; qualifications: string | null; experience: string | null; motivation: string | null; status: "pending" | "approved" | "rejected"; rejection_reason: string | null; created_at: string };

export function personName(person?: Pick<PersonRow, "first_name" | "last_name" | "email"> | null): string {
  const full = [person?.first_name, person?.last_name].filter(Boolean).join(" ").trim();
  return full || person?.email || message("unnamed");
}

// ---------- Cours ----------
export async function listAllCourses(): Promise<AdminCourse[]> {
  const { data, error } = await supabase.from("courses")
    .select("id, name, category, subcategory, discipline_slug, subdiscipline_slug, description, published, archived_at, archive_reason, published_before_archive, course_schedules(id, start_date, end_date, status), course_teachers(teacher_id)")
    .order("name", { ascending: true });
  if (error) fail(error, message("coursesLoad"));
  return ((data ?? []) as AdminCourse[]).map((course) => ({ ...course, course_schedules: [...course.course_schedules].sort((a, b) => a.start_date.localeCompare(b.start_date)) }));
}

async function prepareCourseTranslations(courseId: string): Promise<void> {
  const { error } = await supabase.functions.invoke("translate-published-course", { body: { course_id: courseId } });
  if (error) {
    // La publication du cours ne doit jamais être annulée par une panne du moteur de traduction.
    console.warn("NEXUS SCIENCE: traduction automatique non terminée. Le contenu original reste disponible.", error.message);
  }
}

export async function saveCourse(input: { id?: string; name: string; category: string; subcategory: string | null; discipline_slug: string; subdiscipline_slug: string | null; description: string; published: boolean }, adminId: string): Promise<void> {
  const row = {
    name: input.name.trim(),
    category: input.category.trim(),
    subcategory: input.subcategory?.trim() || null,
    discipline_slug: input.discipline_slug,
    subdiscipline_slug: input.subdiscipline_slug,
    description: input.description.trim() || null,
    published: input.published,
    updated_at: new Date().toISOString(),
  };
  try {
    const result = input.id
      ? await supabase.from("courses").update(row).eq("id", input.id).select("id").maybeSingle()
      : await supabase.from("courses").insert({ ...row, admin_id: adminId }).select("id").maybeSingle();
    if (result.error) fail(result.error, message("courseSave"));
    if (!result.data?.id) throw new Error("The course was not saved. No course ID was returned.");
    if (input.published) await prepareCourseTranslations(result.data.id);
  } catch (cause) {
    if (cause instanceof Error) throw cause;
    throw new Error(message("courseSave"));
  }
}

export async function archiveCourse(id: string, reason: string): Promise<void> {
  const { error } = await supabase.rpc("archive_course", {
    p_course_id: id,
    p_reason: reason.trim(),
  });
  if (error) fail(error, message("courseSave"));
}

export async function unarchiveCourse(id: string, reason: string): Promise<void> {
  const { error } = await supabase.rpc("unarchive_course", {
    p_course_id: id,
    p_reason: reason.trim(),
  });
  if (error) fail(error, message("courseSave"));
}

export async function getCourseArchiveHistory(id?: string) {
  const { data, error } = await supabase.rpc("get_course_archive_history", {
    p_course_id: id ?? null,
    p_limit: 50,
  });
  if (error) fail(error, message("coursesLoad"));
  return data ?? [];
}

export async function addSchedule(courseId: string, start: string, end: string, status: AdminSchedule["status"], adminId: string): Promise<void> {
  const { error } = await supabase.from("course_schedules").insert({ course_id: courseId, start_date: start, end_date: end, status, created_by: adminId });
  if (error) fail(error, message("scheduleAdd"));
}

export async function setScheduleStatus(id: string, status: AdminSchedule["status"]): Promise<void> {
  const { error } = await supabase.from("course_schedules").update({ status, updated_at: new Date().toISOString() }).eq("id", id);
  if (error) fail(error, message("scheduleUpdate"));
}

export async function deleteSchedule(id: string): Promise<void> {
  const { error } = await supabase.from("course_schedules").delete().eq("id", id);
  if (error) fail(error, message("scheduleDelete"));
}

// ---------- Personnes ----------
export async function listPeople(): Promise<PersonRow[]> {
  const { data, error } = await supabase.from("profiles").select("id, first_name, last_name, email, role, created_at").order("created_at", { ascending: true });
  if (error) fail(error, message("peopleLoad"));
  return (data ?? []) as PersonRow[];
}


// ---------- Leçons (administration) ----------
export type AdminLesson = { id: string; course_id: string; title: string; content: string | null; order_index: number; published: boolean };

export async function listCourseLessons(courseId: string): Promise<AdminLesson[]> {
  const { data, error } = await supabase.from("lessons")
    .select("id, course_id, title, content, order_index, published")
    .eq("course_id", courseId)
    .order("order_index", { ascending: true });
  if (error) fail(error, message("lessonsLoad"));
  return (data ?? []) as AdminLesson[];
}

export async function saveLesson(input: { id?: string; course_id: string; title: string; content: string; order_index: number; published: boolean }): Promise<void> {
  const row = { title: input.title.trim(), content: input.content.trim() || null, order_index: input.order_index, published: input.published, updated_at: new Date().toISOString() };
  const { error } = input.id
    ? await supabase.from("lessons").update(row).eq("id", input.id).eq("course_id", input.course_id)
    : await supabase.from("lessons").insert({ ...row, course_id: input.course_id });
  if (error) fail(error, message("lessonSave"));
  if (input.published) await prepareCourseTranslations(input.course_id);
}

export async function deleteLesson(id: string, courseId: string): Promise<void> {
  const { error } = await supabase.from("lessons").delete().eq("id", id).eq("course_id", courseId);
  if (error) fail(error, message("lessonDelete"));
}

// ---------- Inscriptions et enseignants d'un cours ----------
export async function listEnrollments(courseId: string): Promise<EnrollmentRow[]> {
  const { data, error } = await supabase.from("enrollments").select("id, student_id, status, created_at").eq("course_id", courseId).order("created_at", { ascending: false });
  if (error) fail(error, message("enrollmentsLoad"));
  return (data ?? []) as EnrollmentRow[];
}

export async function grantEnrollment(courseId: string, studentId: string, adminId: string): Promise<void> {
  const { error } = await supabase.from("enrollments").upsert({ course_id: courseId, student_id: studentId, status: "active", granted_by: adminId, updated_at: new Date().toISOString() }, { onConflict: "course_id,student_id" });
  if (error) fail(error, "L'accès n'a pas pu être accordé.");
}

export async function setEnrollmentStatus(id: string, status: EnrollmentRow["status"]): Promise<void> {
  const { error } = await supabase.from("enrollments").update({ status, updated_at: new Date().toISOString() }).eq("id", id);
  if (error) fail(error, "L'inscription n'a pas pu être modifiée.");
}

export async function assignTeacher(courseId: string, teacherId: string, reason: string): Promise<void> {
  const { error } = await supabase.rpc("set_course_teacher_assignment", {
    p_course_id: courseId,
    p_teacher_id: teacherId,
    p_assigned: true,
    p_reason: reason.trim(),
  });
  if (error) fail(error, "L'enseignant n'a pas pu être attribué au cours.");
}

export async function unassignTeacher(courseId: string, teacherId: string, reason: string): Promise<void> {
  const { error } = await supabase.rpc("set_course_teacher_assignment", {
    p_course_id: courseId,
    p_teacher_id: teacherId,
    p_assigned: false,
    p_reason: reason.trim(),
  });
  if (error) fail(error, "L'enseignant n'a pas pu être retiré du cours.");
}

// ---------- Invitations et candidatures d'enseignants ----------
export async function listInvitations(): Promise<InvitationRow[]> {
  const { data, error } = await supabase.from("teacher_invitations").select("id, email, expires_at, used_at, revoked_at, created_at").order("created_at", { ascending: false }).limit(50);
  if (error) fail(error, message("invitationsLoad"));
  return (data ?? []) as InvitationRow[];
}

/** Le jeton en clair n'est renvoyé qu'une seule fois, à la création : la base n'en garde que l'empreinte. */
export async function createInvitation(email: string): Promise<{ token: string; email: string; expiresAt: string }> {
  const { data, error } = await supabase.rpc("create_teacher_invitation", { p_email: email });
  if (error) fail(error, "L'invitation n'a pas pu être créée.");
  const row = (Array.isArray(data) ? data[0] : data) as { raw_token: string; email: string; expires_at: string } | undefined;
  if (!row?.raw_token) throw new Error("L'invitation n'a pas pu être créée.");
  return { token: row.raw_token, email: row.email, expiresAt: row.expires_at };
}

export async function revokeInvitation(id: string): Promise<void> {
  const { error } = await supabase.from("teacher_invitations").update({ revoked_at: new Date().toISOString() }).eq("id", id).is("used_at", null).is("revoked_at", null);
  if (error) fail(error, "L'invitation n'a pas pu être annulée.");
}

export async function listApplications(): Promise<ApplicationRow[]> {
  const { data, error } = await supabase.from("teacher_applications").select("id, user_id, specialty, qualifications, experience, motivation, status, rejection_reason, created_at").order("created_at", { ascending: false }).limit(50);
  if (error) fail(error, message("applicationsLoad"));
  return (data ?? []) as ApplicationRow[];
}

export async function approveApplication(id: string): Promise<void> {
  const { error } = await supabase.rpc("approve_teacher_application", { p_application_id: id });
  if (error) fail(error, message("applicationApprove"));
}

export async function rejectApplication(id: string, reason: string): Promise<void> {
  const { error } = await supabase.rpc("reject_teacher_application", { p_application_id: id, p_reason: reason.trim() || null });
  if (error) fail(error, message("applicationReject"));
}


export type CourseTeacherHistoryRow = {
  id: number;
  course_id: string;
  teacher_id: string;
  action: "baseline" | "assigned" | "unassigned";
  actor_id: string | null;
  occurred_at: string;
  source: string;
  reason: string;
};

export type ProfileRoleHistoryRow = {
  id: number;
  profile_id: string;
  old_role: Role | null;
  new_role: Role;
  event_type: "baseline" | "profile_created" | "role_changed";
  actor_id: string | null;
  changed_at: string;
  source: string;
  reason: string;
};

export async function listCourseTeacherHistory(limit = 100): Promise<CourseTeacherHistoryRow[]> {
  const { data, error } = await supabase.rpc("get_course_teacher_history", {
    p_course_id: null,
    p_teacher_id: null,
    p_limit: limit,
  });
  if (error) fail(error, message("coursesLoad"));
  return (data ?? []) as CourseTeacherHistoryRow[];
}

export async function listProfileRoleHistory(limit = 100): Promise<ProfileRoleHistoryRow[]> {
  const { data, error } = await supabase.rpc("get_profile_role_history", {
    p_profile_id: null,
    p_limit: limit,
  });
  if (error) fail(error, message("peopleLoad"));
  return (data ?? []) as ProfileRoleHistoryRow[];
}
