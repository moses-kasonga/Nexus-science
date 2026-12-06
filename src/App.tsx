import { Component, lazy, Suspense, useEffect, useState, type ReactNode } from "react";
import { Link, Route, Routes, useLocation, useNavigate } from "react-router-dom";
import { useAuth } from "./lib/auth";
import { supabase, supabaseConfigured } from "./lib/supabase";
import Home from "./pages/Home";
const CoursePage = lazy(() => import("./pages/CoursePage"));
const AuthPage = lazy(() => import("./pages/AuthPage"));
const Account = lazy(() => import("./pages/Account"));
const CandidateApplicationPage = lazy(() => import("./pages/CandidateApplication"));
const StudentDashboard = lazy(() => import("./pages/StudentDashboard"));
const TeacherInvitation = lazy(() => import("./pages/TeacherInvitation"));
import { LanguageContext, LanguageSetterContext, setActiveLanguage } from "./lib/i18n";
import { pagesText } from "./lib/translations";
const TeacherDashboard = lazy(() => import("./pages/teacher/TeacherDashboard"));
const TeacherCourse = lazy(() => import("./pages/teacher/TeacherCourse"));
const AdminGuard = lazy(() => import("./components/admin/AdminGuard"));
const AdminLayout = lazy(() => import("./components/admin/AdminLayout"));
const AdminDashboard = lazy(() => import("./pages/admin/AdminDashboard"));
const AdminApplications = lazy(() => import("./pages/admin/AdminApplications"));
const AdminTeachers = lazy(() => import("./pages/admin/AdminTeachers"));
const AdminAssessments = lazy(() => import("./pages/admin/AdminAssessments"));
const AdminUsers = lazy(() => import("./pages/admin/AdminUsers"));
const AdminCalendar = lazy(() => import("./pages/admin/AdminCalendar"));
const AdminHomepage = lazy(() => import("./pages/admin/AdminHomepage"));
const AdminFeedback = lazy(() => import("./pages/admin/AdminFeedback"));
const AdminRetention = lazy(() => import("./pages/admin/AdminRetention"));
const AdminInstitutionSettings = lazy(() => import("./pages/admin/AdminInstitutionSettings"));
const AdminAcademicHistory = lazy(() => import("./pages/admin/AdminAcademicHistory"));
const CoursesRoute = lazy(() => import("./pages/admin/routes").then((module) => ({ default: module.CoursesRoute })));
const StudentsRoute = lazy(() => import("./pages/admin/routes").then((module) => ({ default: module.StudentsRoute })));
const MoiseAssistantPage = lazy(() => import("./pages/MoiseAssistantPage"));
const CommunityPage = lazy(() => import("./pages/Community"));

type Language = "fr" | "en" | "pt" | "es";

function readStoredLanguage(): Language {
  try {
    const saved = window.localStorage.getItem("nexus-language");
    return saved === "en" || saved === "pt" || saved === "es" ? saved : "fr";
  } catch (cause) {
    console.warn("[NEXUS language:storage-read]", cause);
    return "fr";
  }
}

function persistLanguage(value: Language): void {
  try {
    window.localStorage.setItem("nexus-language", value);
  } catch (cause) {
    // Keep the in-memory language change usable when browser storage is restricted.
    console.warn("[NEXUS language:storage-write]", cause);
  }
}

class RouteLoadBoundary extends Component<
  { language: Language; children: ReactNode },
  { hasError: boolean }
> {
  state = { hasError: false };

  static getDerivedStateFromError() {
    return { hasError: true };
  }

  componentDidCatch(error: Error) {
    console.error("[NEXUS route-load]", error);
  }

  render() {
    if (this.state.hasError) {
      const messages = {
        fr: { title: "Cette page n’a pas pu être chargée.", body: "La connexion a peut-être été interrompue. Vérifie le réseau puis réessaie.", retry: "Réessayer" },
        en: { title: "This page could not be loaded.", body: "The connection may have been interrupted. Check the network and try again.", retry: "Try again" },
        pt: { title: "Não foi possível carregar esta página.", body: "A ligação pode ter sido interrompida. Verifica a rede e tenta novamente.", retry: "Tentar novamente" },
        es: { title: "No se pudo cargar esta página.", body: "Es posible que se haya interrumpido la conexión. Comprueba la red e inténtalo de nuevo.", retry: "Reintentar" }
      }[this.props.language];

      return (
        <section className="wrap page" role="alert">
          <h1>{messages.title}</h1>
          <p className="muted">{messages.body}</p>
          <button className="btn" type="button" onClick={() => window.location.reload()}>
            {messages.retry}
          </button>
        </section>
      );
    }

    return this.props.children;
  }
}

function Header({ language, setLanguage, dark, toggleTheme, search, setSearch }: {
  language: Language; setLanguage: (value: Language) => void;
  dark: boolean; toggleTheme: () => void; search: string; setSearch: (value: string) => void;
}) {
  const { session, profile, signOut } = useAuth();
  const [menuOpen, setMenuOpen] = useState(false);
  const [searchOpen, setSearchOpen] = useState(false);
  useEffect(() => {
    if (!menuOpen) return;
    const onKeyDown = (event: KeyboardEvent) => { if (event.key === "Escape") setMenuOpen(false); };
    const previousOverflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    window.addEventListener("keydown", onKeyDown);
    return () => {
      document.body.style.overflow = previousOverflow;
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [menuOpen]);
  const labels = {
    fr: { home: "Accueil", account: "Mon compte", community: "Communauté", search: "Rechercher", menu: "Menu", close: "Fermer", calendar: "Candidature", catalog: "Catalogue des formations", faq: "Créer un compte candidat", login: "Se connecter", logout: "Se déconnecter", discover: "Découvrez", journey: "Construire son parcours scientifique", find: "Trouver une formation", learn: "Apprendre et s’évaluer", success: "Préparer sa réussite scientifique", mission: "Notre mission", platform: "La plateforme", disciplines: "Disciplines scientifiques", path: "Votre parcours", courses: "Les formations", practice: "Apprendre par la pratique", theme: "Mode sombre / clair", language:"Choisir la langue", mainNav:"Menu principal", lightMode:"Activer le thème clair", darkMode:"Activer le thème sombre" },
    en: { home: "Home", account: "My account", community: "Community", search: "Search", menu: "Menu", close: "Close", calendar: "Application", catalog: "Course catalogue", faq: "Create candidate account", login: "Sign in", logout: "Sign out", discover: "Discover", journey: "Build your scientific journey", find: "Find a course", learn: "Learn and assess", success: "Prepare for scientific success", mission: "Our mission", platform: "The platform", disciplines: "Scientific disciplines", path: "Your journey", courses: "Courses", practice: "Learn through practice", theme: "Dark / light mode", language:"Choose language", mainNav:"Main menu", lightMode:"Enable light theme", darkMode:"Enable dark theme" },
    pt: { home: "Início", account: "A minha conta", community: "Comunidade", search: "Pesquisar", menu: "Menu", close: "Fechar", calendar: "Candidatura", catalog: "Catálogo de cursos", faq: "Criar conta de candidato", login: "Entrar", logout: "Terminar sessão", discover: "Descubra", journey: "Construa o seu percurso científico", find: "Encontrar um curso", learn: "Aprender e avaliar", success: "Preparar o sucesso científico", mission: "A nossa missão", platform: "A plataforma", disciplines: "Disciplinas científicas", path: "O seu percurso", courses: "Cursos", practice: "Aprender na prática", theme: "Modo escuro / claro", language:"Escolher idioma", mainNav:"Menu principal", lightMode:"Ativar tema claro", darkMode:"Ativar tema escuro" },
    es: { home: "Inicio", account: "Mi cuenta", community: "Comunidad", search: "Buscar", menu: "Menú", close: "Cerrar", calendar: "Solicitud", catalog: "Catálogo de cursos", faq: "Crear cuenta de candidato", login: "Iniciar sesión", logout: "Cerrar sesión", discover: "Descubre", journey: "Construye tu recorrido científico", find: "Encontrar un curso", learn: "Aprender y evaluar", success: "Preparar el éxito científico", mission: "Nuestra misión", platform: "La plataforma", disciplines: "Disciplinas científicas", path: "Tu recorrido", courses: "Cursos", practice: "Aprender con la práctica", theme: "Modo oscuro / claro", language:"Elegir idioma", mainNav:"Menú principal", lightMode:"Activar tema claro", darkMode:"Activar tema oscuro" }
  }[language];
  const closeMenu = () => setMenuOpen(false);
  return (
    <header className="site-header">
      <div className="wrap header-row">
        <Link to="/" className="brand" aria-label={`Nexus Science — ${labels.home}`} onClick={closeMenu}>
          <span className="brand-mark" aria-hidden="true">🧬</span>
          <span>NEXUS <em>SCIENCE</em></span>
        </Link>
        <div className="header-tools">
          <button className="header-icon-button" type="button" onClick={() => setSearchOpen(v => !v)} aria-label={labels.search}>⌕</button>
          <label className="language-picker" aria-label={labels.language}>
            <span aria-hidden="true">{language === "fr" ? "🇫🇷" : language === "en" ? "🇬🇧" : language === "pt" ? "🇵🇹" : "🇪🇸"}</span>
            <select value={language} onChange={(event) => setLanguage(event.target.value as Language)}>
              <option value="fr">FR</option><option value="en">EN</option><option value="pt">PT</option><option value="es">ES</option>
            </select>
          </label>
          <button className="menu-toggle" type="button" aria-expanded={menuOpen} aria-controls="public-menu" onClick={() => setMenuOpen(v => !v)}>
            <span aria-hidden="true">{menuOpen ? "×" : "☰"}</span><span>{menuOpen ? labels.close : labels.menu}</span>
          </button>
        </div>
      </div>
      {searchOpen && <form className="header-search-panel wrap" role="search" onSubmit={event => {
        event.preventDefault();
        setSearchOpen(false);
        if (window.location.pathname !== "/") window.location.assign("/#formations");
        else document.getElementById("formations")?.scrollIntoView({ behavior: "smooth", block: "start" });
      }}>
        <label htmlFor="public-course-search">{labels.search}</label>
        <div className="header-search-control">
          <input id="public-course-search" autoFocus value={search} onChange={e => setSearch(e.target.value)} placeholder={labels.search + "…"} />
          <button type="submit" aria-label={labels.search}>⌕</button>
        </div>
        <small>{language === "fr" ? "Rechercher dans le catalogue des formations" : language === "pt" ? "Pesquisar no catálogo de cursos" : language === "es" ? "Buscar en el catálogo de cursos" : "Search the course catalogue"}</small>
      </form>}
      {menuOpen && <>
        <button className="public-menu-backdrop" type="button" aria-label={labels.close} onClick={closeMenu} />
        <aside className="public-menu" id="public-menu" role="dialog" aria-modal="true" aria-label={labels.menu}>
        <div className="public-menu-top">
          <strong>{labels.menu}</strong>
          <div className="public-menu-actions">
            <button className="menu-theme" type="button" onClick={toggleTheme} aria-label={dark ? labels.lightMode : labels.darkMode} title={labels.theme}>{dark ? "☀️" : "🌙"}<span>{dark ? (language === "fr" ? "Clair" : language === "pt" ? "Claro" : language === "es" ? "Claro" : "Light") : (language === "fr" ? "Sombre" : language === "pt" ? "Escuro" : language === "es" ? "Oscuro" : "Dark")}</span></button>
            <button className="menu-close" type="button" onClick={closeMenu}>{labels.close} ×</button>
          </div>
        </div>
        <nav aria-label={labels.mainNav}>
          <Link to="/" onClick={closeMenu}>{labels.home}</Link>
          <Link to="/#formations" onClick={closeMenu}>{labels.catalog}</Link>
          {session && <Link to="/compte" onClick={closeMenu}>{labels.account}</Link>}
          {session && <Link to="/community" onClick={closeMenu}>{labels.community}</Link>}
          {session && <Link to="/candidature" onClick={closeMenu}>{labels.calendar}</Link>}
          {session ? <button className="menu-auth-action" type="button" onClick={() => { if (window.confirm(labels.logout + " ?")) { closeMenu(); void signOut(); } }}>{labels.logout}</button> : <Link to="/connexion" onClick={closeMenu}>{labels.login} ↗</Link>}
          {profile?.role === "admin" && <Link to="/admin" onClick={closeMenu}>{pagesText[language].menuAdmin}</Link>}
          {profile?.role === "teacher" && <Link to="/enseignant" onClick={closeMenu}>{pagesText[language].menuTeacher}</Link>}
        </nav>
        <div className="public-menu-groups">
          <details open>
            <summary>{labels.discover}</summary>
            <Link to="/#mission" onClick={closeMenu}>{labels.mission}</Link>
            <Link to="/#plateforme" onClick={closeMenu}>{labels.platform}</Link>
            <Link to="/#decouvrir" onClick={closeMenu}>{labels.disciplines}</Link>
          </details>
          <details><summary>{labels.journey}</summary><Link to="/#parcours" onClick={closeMenu}>{labels.path}</Link></details>
          <details><summary>{labels.find}</summary><Link to="/#formations" onClick={closeMenu}>{labels.courses}</Link></details>
          <details><summary>{labels.learn}</summary><Link to="/#apprendre" onClick={closeMenu}>{labels.practice}</Link></details>
          <details><summary>{labels.success}</summary><Link to="/#parcours" onClick={closeMenu}>{labels.path}</Link></details>
        </div>
        <div className="public-menu-footer">
          <span>🧬 NEXUS SCIENCE</span>
          <small>{language === "fr" ? "Apprendre · Comprendre · Progresser" : language === "pt" ? "Aprender · Compreender · Progredir" : language === "es" ? "Aprender · Comprender · Progresar" : "Learn · Understand · Progress"}</small>
        </div>
        </aside>
      </>}
    </header>
  );
}
export default function App() {
  const location = useLocation();
  const navigate = useNavigate();
  const { session, profile } = useAuth();
  useEffect(() => {
    const recoveryHash = new URLSearchParams(location.hash.replace(/^#/, "")).get("type") === "recovery";
    const recoveryQuery = new URLSearchParams(location.search).get("type") === "recovery";
    if ((recoveryHash || recoveryQuery) && location.pathname !== "/mot-de-passe-oublie") {
      navigate({ pathname: "/mot-de-passe-oublie", search: location.search, hash: location.hash }, { replace: true });
    }
  }, [location.hash, location.pathname, location.search, navigate]);
  const studentArea = location.pathname.startsWith("/espace-etudiant");
  const [language, setLanguage] = useState<Language>(readStoredLanguage);
  setActiveLanguage(language); // lu par les messages d'erreur hors composants
  const changeLanguage = (value: Language) => { persistLanguage(value); setLanguage(value); if (session) void supabase.from("profiles").update({ preferred_language: value }).eq("id", session.user.id); };
  useEffect(() => { const preferred = profile?.preferred_language; if (preferred === "fr" || preferred === "en" || preferred === "pt" || preferred === "es") { setLanguage(preferred); persistLanguage(preferred); } }, [profile?.preferred_language]);
  const [dark, setDark] = useState(() => window.matchMedia?.("(prefers-color-scheme: dark)").matches ?? false);
  const [search, setSearch] = useState("");
  useEffect(() => { document.documentElement.dataset.theme = dark ? "dark" : "light"; }, [dark]);
  return (
    <LanguageContext.Provider value={language}>
      <LanguageSetterContext.Provider value={changeLanguage}>
      {!studentArea && <><a href="#contenu" className="skip">{pagesText[language].skip}</a><Header language={language} setLanguage={changeLanguage} dark={dark} toggleTheme={() => setDark(value => !value)} search={search} setSearch={setSearch} /></>}
      <main id="contenu">
        {!supabaseConfigured && <div className="wrap"><p className="notice error" role="alert">{pagesText[language].notConfigured}</p></div>}
        <RouteLoadBoundary language={language}>
        <Suspense fallback={
          <section className="wrap page">
            <p className="muted" role="status" aria-live="polite">
              {language === "fr" ? "Chargement…" : language === "pt" ? "A carregar…" : language === "es" ? "Cargando…" : "Loading…"}
            </p>
          </section>
        }>
        <Routes>
          <Route path="/" element={<Home language={language} search={search} />} />
          <Route path="/cours/:id" element={<CoursePage language={language} />} />
          <Route path="/connexion" element={<AuthPage mode="login" />} />
          <Route path="/inscription" element={<AuthPage mode="register" />} />
          <Route path="/mot-de-passe-oublie" element={<AuthPage mode="reset" />} />
          <Route path="/compte" element={<Account />} />
          <Route path="/moise" element={<MoiseAssistantPage />} />
          <Route path="/community" element={<CommunityPage />} />
          <Route path="/candidature" element={<CandidateApplicationPage />} />
          <Route path="/espace-etudiant" element={<StudentDashboard />} />
          <Route path="/enseignant/invitation" element={<TeacherInvitation />} />
          <Route path="/enseignant" element={<TeacherDashboard />} />
          <Route path="/enseignant/cours/:id" element={<TeacherCourse />} />
          <Route path="/admin" element={<AdminGuard><AdminLayout /></AdminGuard>}>
            <Route index element={<AdminDashboard />} />
            <Route path="candidatures" element={<AdminApplications />} />
            <Route path="formations" element={<CoursesRoute />} />
            <Route path="eleves" element={<StudentsRoute />} />
            <Route path="enseignants" element={<AdminTeachers />} />
            <Route path="evaluations" element={<AdminAssessments />} />
            <Route path="utilisateurs" element={<AdminUsers />} />
            <Route path="calendrier" element={<AdminCalendar />} />
            <Route path="accueil" element={<AdminHomepage />} />
            <Route path="feedback" element={<AdminFeedback />} />
            <Route path="suppressions" element={<AdminRetention />} />
            <Route path="parametres" element={<AdminInstitutionSettings />} />
            <Route path="historique-academique" element={<AdminAcademicHistory />} />
          </Route>
          <Route path="*" element={<section className="wrap page"><h1>{pagesText[language].notFound}</h1><p><Link to="/">{pagesText[language].backToHome}</Link></p></section>} />
        </Routes>
        </Suspense>
        </RouteLoadBoundary>
      </main>
      {!studentArea && location.pathname !== "/community" && !location.pathname.startsWith("/community/") && <footer className="site-footer"><div className="wrap footer-brand"><strong>🧬 NEXUS SCIENCE</strong><span>{pagesText[language].footer1}</span><span>{pagesText[language].footer2}</span></div></footer>}
      </LanguageSetterContext.Provider>
    </LanguageContext.Provider>
  );
}
