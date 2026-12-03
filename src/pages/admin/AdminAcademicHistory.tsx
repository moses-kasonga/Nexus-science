import { useCallback, useEffect, useMemo, useState } from "react";
import {
  listAllCourses,
  listCourseTeacherHistory,
  listPeople,
  listProfileRoleHistory,
  personName,
  type AdminCourse,
  type CourseTeacherHistoryRow,
  type PersonRow,
  type ProfileRoleHistoryRow,
} from "../../lib/adminData";
import { dateLocale, useLanguage, useT } from "../../lib/i18n";
import { Feedback, errorText } from "./shared";

export default function AdminAcademicHistory() {
  const language = useLanguage();
  const locale = dateLocale[language];
  const t = useT({
    fr: {
      eyebrow: "Traçabilité et intégrité académique",
      title: "Historique académique",
      intro: "Journal append-only des affectations enseignant–formation et des changements de rôle. Les instantanés initiaux marquent le début de la traçabilité et ne reconstituent pas les événements antérieurs.",
      assignments: "Affectations des enseignants",
      roles: "Changements de rôle",
      loading: "Chargement de l’historique…",
      reload: "Actualiser",
      noAssignments: "Aucun événement d’affectation enregistré.",
      noRoles: "Aucun événement de rôle enregistré.",
      course: "Formation",
      teacher: "Enseignant",
      profile: "Compte",
      oldRole: "Ancien rôle",
      newRole: "Nouveau rôle",
      actor: "Auteur de l’action",
      reason: "Motif",
      baseline: "Instantané initial",
      assigned: "Enseignant attribué",
      unassigned: "Affectation retirée",
      profileCreated: "Création du profil",
      roleChanged: "Rôle modifié",
      student: "Élève",
      teacherRole: "Enseignant",
      admin: "Administrateur",
      unknownActor: "Acteur non identifié",
      deletedProfile: "Profil supprimé",
      deletedCourse: "Formation supprimée",
      error: "Impossible de charger l’historique académique.",
      limit: "Les 100 événements les plus récents de chaque catégorie sont affichés.",
    },
    en: {
      eyebrow: "Academic traceability and integrity",
      title: "Academic history",
      intro: "Append-only log of teacher–course assignments and role changes. Initial snapshots mark the start of traceability and do not reconstruct earlier events.",
      assignments: "Teacher assignments",
      roles: "Role changes",
      loading: "Loading history…",
      reload: "Refresh",
      noAssignments: "No assignment events recorded.",
      noRoles: "No role events recorded.",
      course: "Course",
      teacher: "Teacher",
      profile: "Account",
      oldRole: "Previous role",
      newRole: "New role",
      actor: "Actor",
      reason: "Reason",
      baseline: "Initial snapshot",
      assigned: "Teacher assigned",
      unassigned: "Assignment removed",
      profileCreated: "Profile created",
      roleChanged: "Role changed",
      student: "Student",
      teacherRole: "Teacher",
      admin: "Administrator",
      unknownActor: "Unknown actor",
      deletedProfile: "Deleted profile",
      deletedCourse: "Deleted course",
      error: "Unable to load academic history.",
      limit: "The 100 most recent events in each category are shown.",
    },
    pt: {
      eyebrow: "Rastreabilidade e integridade académica",
      title: "Histórico académico",
      intro: "Registo append-only das atribuições professor–curso e das alterações de função. Os instantâneos iniciais marcam o início da rastreabilidade e não reconstroem eventos anteriores.",
      assignments: "Atribuições de professores",
      roles: "Alterações de função",
      loading: "A carregar o histórico…",
      reload: "Atualizar",
      noAssignments: "Não existem eventos de atribuição registados.",
      noRoles: "Não existem eventos de função registados.",
      course: "Curso",
      teacher: "Professor",
      profile: "Conta",
      oldRole: "Função anterior",
      newRole: "Nova função",
      actor: "Autor da ação",
      reason: "Motivo",
      baseline: "Instantâneo inicial",
      assigned: "Professor atribuído",
      unassigned: "Atribuição removida",
      profileCreated: "Perfil criado",
      roleChanged: "Função alterada",
      student: "Aluno",
      teacherRole: "Professor",
      admin: "Administrador",
      unknownActor: "Autor não identificado",
      deletedProfile: "Perfil eliminado",
      deletedCourse: "Curso eliminado",
      error: "Não foi possível carregar o histórico académico.",
      limit: "São apresentados os 100 eventos mais recentes de cada categoria.",
    },
    es: {
      eyebrow: "Trazabilidad e integridad académica",
      title: "Historial académico",
      intro: "Registro append-only de las asignaciones profesor–curso y de los cambios de rol. Las instantáneas iniciales marcan el comienzo de la trazabilidad y no reconstruyen eventos anteriores.",
      assignments: "Asignaciones de profesores",
      roles: "Cambios de rol",
      loading: "Cargando historial…",
      reload: "Actualizar",
      noAssignments: "No hay eventos de asignación registrados.",
      noRoles: "No hay eventos de rol registrados.",
      course: "Curso",
      teacher: "Profesor",
      profile: "Cuenta",
      oldRole: "Rol anterior",
      newRole: "Nuevo rol",
      actor: "Autor de la acción",
      reason: "Motivo",
      baseline: "Instantánea inicial",
      assigned: "Profesor asignado",
      unassigned: "Asignación retirada",
      profileCreated: "Perfil creado",
      roleChanged: "Rol cambiado",
      student: "Alumno",
      teacherRole: "Profesor",
      admin: "Administrador",
      unknownActor: "Autor no identificado",
      deletedProfile: "Perfil eliminado",
      deletedCourse: "Curso eliminado",
      error: "No se pudo cargar el historial académico.",
      limit: "Se muestran los 100 eventos más recientes de cada categoría.",
    },
  });

  const [teacherHistory, setTeacherHistory] = useState<CourseTeacherHistoryRow[]>([]);
  const [roleHistory, setRoleHistory] = useState<ProfileRoleHistoryRow[]>([]);
  const [courses, setCourses] = useState<AdminCourse[]>([]);
  const [people, setPeople] = useState<PersonRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  const reload = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const [assignments, roles, courseRows, peopleRows] = await Promise.all([
        listCourseTeacherHistory(100),
        listProfileRoleHistory(100),
        listAllCourses(),
        listPeople(),
      ]);
      setTeacherHistory(assignments);
      setRoleHistory(roles);
      setCourses(courseRows);
      setPeople(peopleRows);
    } catch (cause) {
      setError(errorText(cause) || t.error);
    } finally {
      setLoading(false);
    }
  }, [t.error]);

  useEffect(() => { void reload(); }, [reload]);

  const peopleById = useMemo(() => new Map(people.map((person) => [person.id, person])), [people]);
  const coursesById = useMemo(() => new Map(courses.map((course) => [course.id, course])), [courses]);

  function resolvePerson(id: string | null) {
    if (!id) return t.unknownActor;
    const person = peopleById.get(id);
    return person ? personName(person) : t.deletedProfile + " (" + id.slice(0, 8) + ")";
  }

  function resolveCourse(id: string) {
    const course = coursesById.get(id);
    return course?.name ?? t.deletedCourse + " (" + id.slice(0, 8) + ")";
  }

  function roleLabel(role: ProfileRoleHistoryRow["new_role"] | null) {
    if (role === "student") return t.student;
    if (role === "teacher") return t.teacherRole;
    if (role === "admin") return t.admin;
    return "—";
  }

  function eventDate(value: string) {
    return new Intl.DateTimeFormat(locale, {
      dateStyle: "medium",
      timeStyle: "short",
    }).format(new Date(value));
  }

  function assignmentLabel(action: CourseTeacherHistoryRow["action"]) {
    if (action === "baseline") return t.baseline;
    return action === "assigned" ? t.assigned : t.unassigned;
  }

  function roleEventLabel(event: ProfileRoleHistoryRow) {
    if (event.event_type === "baseline") return t.baseline;
    if (event.event_type === "profile_created") return t.profileCreated;
    return t.roleChanged + ": " + roleLabel(event.old_role) + " → " + roleLabel(event.new_role);
  }

  return (
    <section aria-labelledby="admin-academic-history-title">
      <div className="admin-page-heading">
        <div>
          <p className="eyebrow">{t.eyebrow}</p>
          <h2 id="admin-academic-history-title">{t.title}</h2>
        </div>
        <button className="btn small" type="button" onClick={() => void reload()} disabled={loading}>
          {t.reload}
        </button>
      </div>
      <p className="muted">{t.intro}</p>
      <Feedback error={error} />
      {loading && <p className="muted" role="status">{t.loading}</p>}
      <p className="muted small-text">{t.limit}</p>

      {!loading && (
        <>
          <section className="panel" aria-labelledby="teacher-assignment-history-title">
            <h3 id="teacher-assignment-history-title">{t.assignments}</h3>
            {teacherHistory.length === 0 ? (
              <p className="muted">{t.noAssignments}</p>
            ) : (
              <ul className="stack tight">
                {teacherHistory.map((event) => (
                  <li className="panel" key={event.id}>
                    <div className="row between">
                      <strong>{assignmentLabel(event.action)}</strong>
                      <span className="muted small-text">{eventDate(event.occurred_at)}</span>
                    </div>
                    <p><strong>{t.course} :</strong> {resolveCourse(event.course_id)}</p>
                    <p><strong>{t.teacher} :</strong> {resolvePerson(event.teacher_id)}</p>
                    <p><strong>{t.actor} :</strong> {resolvePerson(event.actor_id)}</p>
                    <p><strong>{t.reason} :</strong> {event.reason}</p>
                    <p className="tag">{event.source}</p>
                  </li>
                ))}
              </ul>
            )}
          </section>

          <section className="panel" aria-labelledby="profile-role-history-title">
            <h3 id="profile-role-history-title">{t.roles}</h3>
            {roleHistory.length === 0 ? (
              <p className="muted">{t.noRoles}</p>
            ) : (
              <ul className="stack tight">
                {roleHistory.map((event) => (
                  <li className="panel" key={event.id}>
                    <div className="row between">
                      <strong>{roleEventLabel(event)}</strong>
                      <span className="muted small-text">{eventDate(event.changed_at)}</span>
                    </div>
                    <p><strong>{t.profile} :</strong> {resolvePerson(event.profile_id)}</p>
                    <p><strong>{t.oldRole} :</strong> {roleLabel(event.old_role)}</p>
                    <p><strong>{t.newRole} :</strong> {roleLabel(event.new_role)}</p>
                    <p><strong>{t.actor} :</strong> {resolvePerson(event.actor_id)}</p>
                    <p><strong>{t.reason} :</strong> {event.reason}</p>
                    <p className="tag">{event.source}</p>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </>
      )}
    </section>
  );
}
