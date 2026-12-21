import { useCallback, useState } from 'react';
import { useFocusEffect } from 'expo-router';
import { RefreshControl, ScrollView, StyleSheet } from 'react-native';

import { Text, View } from '@/components/Themed';
import { supabase } from '@/lib/supabase';

type EventRecord = {
  id: string;
  status: 'draft' | 'open' | 'closed';
  venue_id: string;
  source_layout_version_id: string;
  created_at: string;
};

export default function EventsScreen() {
  const [events, setEvents] = useState<EventRecord[]>([]);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  const loadEvents = useCallback(async () => {
    setErrorMessage(null);
    try {
      const { data, error } = await supabase
        .from('events')
        .select('id, status, venue_id, source_layout_version_id, created_at')
        .order('created_at', { ascending: false });
      if (error) throw error;
      setEvents((data ?? []) as EventRecord[]);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to load events. Try again.');
    } finally {
      setLoading(false);
    }
  }, []);

  useFocusEffect(
    useCallback(() => {
      void loadEvents();
    }, [loadEvents]),
  );

  const refresh = async () => {
    setRefreshing(true);
    await loadEvents();
    setRefreshing(false);
  };

  return (
    <ScrollView
      contentContainerStyle={styles.content}
      refreshControl={<RefreshControl onRefresh={refresh} refreshing={refreshing} />}
    >
      <Text style={styles.eyebrow}>EVENT WORKSPACE</Text>
      <Text style={styles.title}>Events</Text>
      <Text style={styles.subtitle}>
        Events use an immutable copy of the published layout they were created from.
      </Text>
      {errorMessage ? <Text style={styles.error}>{errorMessage}</Text> : null}
      {loading ? <Text style={styles.muted}>Loading events…</Text> : null}
      {!loading && events.length === 0 ? <Text style={styles.muted}>No events yet. Create one from a published venue layout.</Text> : null}
      {events.map((event) => (
        <View key={event.id} style={styles.eventRow}>
          <Text style={styles.eventTitle}>Event {event.id.slice(0, 8)}</Text>
          <Text style={styles.status}>{event.status}</Text>
          <Text style={styles.muted}>Venue {event.venue_id.slice(0, 8)} · Layout {event.source_layout_version_id.slice(0, 8)}</Text>
        </View>
      ))}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  content: { gap: 16, padding: 24, paddingBottom: 48 },
  eyebrow: { fontSize: 12, fontWeight: '700', letterSpacing: 1.5, opacity: 0.65 },
  title: { fontSize: 32, fontWeight: '800' },
  subtitle: { fontSize: 16, lineHeight: 24, opacity: 0.75 },
  eventRow: { borderBottomColor: '#e5e7eb', borderBottomWidth: 1, gap: 4, paddingBottom: 14, paddingTop: 4 },
  eventTitle: { fontSize: 17, fontWeight: '700' },
  status: { color: '#2563eb', fontSize: 14, fontWeight: '700', textTransform: 'capitalize' },
  muted: { fontSize: 14, lineHeight: 20, opacity: 0.7 },
  error: { color: '#dc2626', lineHeight: 20 },
});
