import { createContext, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import type { Session } from "@supabase/supabase-js";
import { supabase } from "./supabase";

export type Role = "student" | "teacher" | "admin";
export type Profile = {
  id: string;
  first_name: string | null;
  last_name: string | null;
  email: string | null;
  avatar_url: string | null;
  role: Role;
  preferred_language?: "fr" | "en" | "pt" | "es";
};

type AuthState = {
  session: Session | null;
  userId: string | null;
  profile: Profile | null;
  loading: boolean;
  signOut: () => Promise<void>;
};

const AuthContext = createContext<AuthState | null>(null);

export const roleLabel: Record<Role, string> = {
  student: "Élève",
  teacher: "Enseignant",
  admin: "Administrateur"
};

export function displayName(profile: Profile | null, fallbackEmail?: string | null): string {
  const full = [profile?.first_name, profile?.last_name].filter(Boolean).join(" ").trim();
  return full || profile?.email || fallbackEmail || "Mon compte";
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [userId, setUserId] = useState<string | null>(null);
  const [profile, setProfile] = useState<Profile | null>(null);
  const [authInitialized, setAuthInitialized] = useState(false);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let active = true;

    const initializeSession = async () => {
      try {
        const { data, error } = await supabase.auth.getSession();
        if (error) throw error;
        if (active) setSession(data.session);
      } catch {
        if (active) {
          setSession(null);
          setUserId(null);
          setProfile(null);
        }
      } finally {
        if (active) setAuthInitialized(true);
      }
    };

    const { data: subscription } = supabase.auth.onAuthStateChange((event, nextSession) => {
      setSession(nextSession);
      if (event === "INITIAL_SESSION") setAuthInitialized(true);
      if (!nextSession) {
        setUserId(null);
        setProfile(null);
        setLoading(false);
      }
    });

    void initializeSession();

    return () => {
      active = false;
      subscription.subscription.unsubscribe();
    };
  }, []);

  useEffect(() => {
    if (!authInitialized) return;

    let active = true;

    const verifyIdentityAndLoadProfile = async () => {
      if (!session) {
        setUserId(null);
        setProfile(null);
        setLoading(false);
        return;
      }

      setLoading(true);
      setUserId(null);

      try {
        const { data: authData, error: authError } = await supabase.auth.getUser();
        if (authError) throw authError;
        if (!authData.user || authData.user.id !== session.user.id) {
          throw new Error("The authenticated identity could not be verified.");
        }

        if (!active) return;
        const verifiedId = authData.user.id;
        setUserId(verifiedId);

        try {
          let result = await supabase
            .from("profiles")
            .select("id, first_name, last_name, email, avatar_url, role, preferred_language")
            .eq("id", verifiedId)
            .maybeSingle();

          // Keep compatibility with deployments where preferred_language is not migrated yet.
          if (result.error && (result.error.code === "42703" || result.error.code === "PGRST204")) {
            result = await supabase
              .from("profiles")
              .select("id, first_name, last_name, email, avatar_url, role")
              .eq("id", verifiedId)
              .maybeSingle();
          }

          if (result.error) throw result.error;
          if (active) setProfile((result.data as Profile | null) ?? null);
        } catch {
          if (active) setProfile(null);
        }
      } catch {
        if (active) {
          setUserId(null);
          setProfile(null);
        }
      } finally {
        if (active) setLoading(false);
      }
    };

    void verifyIdentityAndLoadProfile();

    return () => {
      active = false;
    };
  }, [authInitialized, session?.access_token, session?.user.id]);

  const signOut = async () => {
    try {
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    } catch (cause) {
      throw cause;
    } finally {
      // Auth state listener clears the verified identity after sign-out completes.
    }
  };

  const value = useMemo<AuthState>(
    () => ({ session, userId, profile, loading, signOut }),
    [session, userId, profile, loading]
  );

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

export function useAuth(): AuthState {
  const value = useContext(AuthContext);
  if (!value) throw new Error("useAuth doit être utilisé dans AuthProvider");
  return value;
}
