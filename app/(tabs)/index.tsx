import { useCallback, useEffect, useState } from 'react';
import { router } from 'expo-router';
import type { Href } from 'expo-router';
import { Pressable, RefreshControl, ScrollView, StyleSheet, TextInput } from 'react-native';

import { Text, View } from '@/components/Themed';
import { supabase } from '@/lib/supabase';
import { useSession } from '@/providers/SessionProvider';

type Venue = {
  id: string;
  name: string;
  description: string | null;
  created_at: string;
};

export default function TabOneScreen() {
  const { session } = useSession();
  const [venues, setVenues] = useState<Venue[]>([]);
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  const loadVenues = useCallback(async () => {
    setErrorMessage(null);
    try {
      const { data, error } = await supabase
        .from('venues')
        .select('id, name, description, created_at')
        .order('created_at', { ascending: false });

      if (error) {
        setErrorMessage(error.message);
      } else {
        setVenues((data ?? []) as Venue[]);
      }
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to load venues. Try again.');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void loadVenues();
  }, [loadVenues]);

  const createVenue = async () => {
    const trimmedName = name.trim();
    if (!trimmedName) {
      setErrorMessage('Give the venue a name before creating it.');
      return;
    }

    setSaving(true);
    setErrorMessage(null);
    try {
      const { error } = await supabase.rpc('create_venue', {
        p_name: trimmedName,
        p_description: description.trim() || null,
      });

      if (error) {
        setErrorMessage(error.message);
        return;
      }

      setName('');
      setDescription('');
      await loadVenues();
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to create the venue. Try again.');
    } finally {
      setSaving(false);
    }
  };

  const refresh = async () => {
    setRefreshing(true);
    await loadVenues();
    setRefreshing(false);
  };

  return (
    <ScrollView
      contentContainerStyle={styles.content}
      refreshControl={<RefreshControl onRefresh={refresh} refreshing={refreshing} />}
    >
      <Text style={styles.eyebrow}>YOUR WORKSPACE</Text>
      <Text style={styles.title}>Venues</Text>
      <Text style={styles.subtitle}>
        Signed in as {session?.user.email ?? 'your account'}. Create a venue to begin building its seating layout.
      </Text>

      <View style={styles.card}>
        <Text style={styles.cardTitle}>Create a venue</Text>
        <TextInput
          onChangeText={setName}
          placeholder="Venue name"
          placeholderTextColor="#6b7280"
          style={styles.input}
          value={name}
        />
        <TextInput
          multiline
          onChangeText={setDescription}
          placeholder="Description (optional)"
          placeholderTextColor="#6b7280"
          style={[styles.input, styles.multilineInput]}
          value={description}
        />
        <Pressable
          accessibilityRole="button"
          disabled={saving}
          onPress={createVenue}
          style={({ pressed }) => [styles.primaryButton, pressed && styles.pressed, saving && styles.disabled]}
        >
          <Text style={styles.primaryButtonText}>{saving ? 'Creating…' : 'Create venue'}</Text>
        </Pressable>
      </View>

      {errorMessage ? <Text style={styles.error}>{errorMessage}</Text> : null}
      <Text style={styles.sectionTitle}>Your venues</Text>
      {loading ? <Text style={styles.muted}>Loading venues…</Text> : null}
      {!loading && venues.length === 0 ? <Text style={styles.muted}>No venues yet. Create your first one above.</Text> : null}
      {venues.map((venue) => (
        <Pressable
          key={venue.id}
          onPress={() => router.push({ pathname: '/venues/[venueId]', params: { venueId: venue.id } } as unknown as Href)}
          style={({ pressed }) => [styles.venueRow, pressed && styles.pressed]}
        >
          <Text style={styles.venueName}>{venue.name}</Text>
          {venue.description ? <Text style={styles.muted}>{venue.description}</Text> : null}
          <Text style={styles.openLink}>Open layout editor →</Text>
        </Pressable>
      ))}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  content: { gap: 16, padding: 24, paddingBottom: 48 },
  eyebrow: { fontSize: 12, fontWeight: '700', letterSpacing: 1.5, opacity: 0.65 },
  title: { fontSize: 32, fontWeight: '800' },
  subtitle: { fontSize: 16, lineHeight: 24, opacity: 0.75 },
  card: { borderColor: '#d1d5db', borderRadius: 16, borderWidth: 1, gap: 12, padding: 16 },
  cardTitle: { fontSize: 18, fontWeight: '700' },
  input: { backgroundColor: '#f3f4f6', borderRadius: 10, fontSize: 16, paddingHorizontal: 14, paddingVertical: 12 },
  multilineInput: { minHeight: 72, textAlignVertical: 'top' },
  primaryButton: { alignItems: 'center', backgroundColor: '#2563eb', borderRadius: 10, minHeight: 48, justifyContent: 'center', paddingHorizontal: 16 },
  primaryButtonText: { color: '#fff', fontSize: 15, fontWeight: '700' },
  sectionTitle: { fontSize: 20, fontWeight: '700', marginTop: 8 },
  venueRow: { borderBottomColor: '#e5e7eb', borderBottomWidth: 1, gap: 4, paddingBottom: 14, paddingTop: 4 },
  venueName: { fontSize: 17, fontWeight: '700' },
  openLink: { color: '#2563eb', fontSize: 14, fontWeight: '600', marginTop: 4 },
  muted: { fontSize: 14, lineHeight: 20, opacity: 0.7 },
  error: { color: '#dc2626', lineHeight: 20 },
  pressed: { opacity: 0.8 },
  disabled: { opacity: 0.5 },
});
