import { useCallback, useEffect, useState } from "react";
import { supabase } from "../lib/supabase";

type NotificationRow = {
  id: string;
  assessment_id: string;
  notification_type: string;
  title: string;
  body: string;
  read_at: string | null;
  created_at: string;
};

export default function AssessmentCorrectionNotifications() {
  const [items, setItems] = useState<NotificationRow[]>([]);
  const [error, setError] = useState("");
  const [busyId, setBusyId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setError("");
      const { data, error: failure } = await supabase
        .from("assessment_correction_notifications")
        .select("id,assessment_id,notification_type,title,body,read_at,created_at")
        .order("created_at", { ascending: false })
        .limit(8);

      if (failure) throw failure;
      setItems((data ?? []) as NotificationRow[]);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Impossible de charger les notifications.");
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  async function markRead(id: string) {
    setBusyId(id);
    try {
      setError("");
      const { error: failure } = await supabase
        .from("assessment_correction_notifications")
        .update({ read_at: new Date().toISOString() })
        .eq("id", id)
        .is("read_at", null);

      if (failure) throw failure;
      setItems((current) => current.map((item) =>
        item.id === id ? { ...item, read_at: new Date().toISOString() } : item
      ));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Impossible de marquer cette notification comme lue.");
    } finally {
      setBusyId(null);
    }
  }

  if (items.length === 0 && !error) return null;

  return (
    <section className="panel stack tight" aria-label="Notifications de correction">
      <div className="row between">
        <strong>Notifications</strong>
        <button className="btn small" type="button" onClick={() => void load()}>Actualiser</button>
      </div>
      {error && <p className="notice error" role="alert">{error}</p>}
      <ul className="stack tight">
        {items.map((item) => (
          <li key={item.id} className="panel">
            <div className="row between">
              <strong>{item.title}</strong>
              {!item.read_at && <span className="tag">Nouveau</span>}
            </div>
            <p className="small-text">{item.body}</p>
            <p className="muted small-text">{new Date(item.created_at).toLocaleString()}</p>
            {!item.read_at && (
              <button
                className="btn small"
                type="button"
                disabled={busyId === item.id}
                onClick={() => void markRead(item.id)}
              >
                {busyId === item.id ? "…" : "Marquer comme lu"}
              </button>
            )}
          </li>
        ))}
      </ul>
    </section>
  );
}
