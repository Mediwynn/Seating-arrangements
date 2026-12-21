import { Redirect, router, useLocalSearchParams } from 'expo-router';
import type { Href } from 'expo-router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { Pressable, ScrollView, StyleSheet, TextInput } from 'react-native';

import { Text, View } from '@/components/Themed';
import { supabase } from '@/lib/supabase';
import { useSession } from '@/providers/SessionProvider';

type Venue = {
  id: string;
  name: string;
  description: string | null;
};

type LayoutVersion = {
  id: string;
  name: string | null;
  status: 'draft' | 'published';
  revision: number;
  published_at: string | null;
};

type LayoutElement = {
  id: string;
  name: string | null;
  element_type: string;
  tracking_mode: 'none' | 'individual' | 'numerical';
  capacity: number | null;
  depth: number;
};

type LayoutSeat = {
  id: string;
  element_id: string;
  label: string | null;
};

const trackingModes: LayoutElement['tracking_mode'][] = ['none', 'individual', 'numerical'];

export default function VenueLayoutScreen() {
  const { session, loading: sessionLoading } = useSession();
  const { venueId } = useLocalSearchParams<{ venueId: string }>();
  const [venue, setVenue] = useState<Venue | null>(null);
  const [layouts, setLayouts] = useState<LayoutVersion[]>([]);
  const [elements, setElements] = useState<LayoutElement[]>([]);
  const [seats, setSeats] = useState<LayoutSeat[]>([]);
  const [selectedLayoutId, setSelectedLayoutId] = useState<string | null>(null);
  const [layoutName, setLayoutName] = useState('Main layout');
  const [elementName, setElementName] = useState('');
  const [elementType, setElementType] = useState('section');
  const [trackingMode, setTrackingMode] = useState<LayoutElement['tracking_mode']>('none');
  const [capacity, setCapacity] = useState('');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  const selectedLayout = useMemo(
    () => layouts.find((layout) => layout.id === selectedLayoutId) ?? null,
    [layouts, selectedLayoutId],
  );

  const loadElements = useCallback(async (layoutId: string) => {
    const [elementsResult, seatsResult] = await Promise.all([
      supabase
        .from('layout_elements')
        .select('id, name, element_type, tracking_mode, capacity, depth')
        .eq('layout_version_id', layoutId)
        .order('depth', { ascending: true })
        .order('created_at', { ascending: true }),
      supabase
        .from('layout_seats')
        .select('id, element_id, label')
        .eq('layout_version_id', layoutId)
        .order('created_at', { ascending: true }),
    ]);

    if (elementsResult.error) {
      setErrorMessage(elementsResult.error.message);
      return;
    }
    if (seatsResult.error) {
      setErrorMessage(seatsResult.error.message);
      return;
    }
    setElements((elementsResult.data ?? []) as LayoutElement[]);
    setSeats((seatsResult.data ?? []) as LayoutSeat[]);
  }, []);

  const loadWorkspace = useCallback(async (preferredLayoutId?: string) => {
    if (!venueId) return;
    setLoading(true);
    setErrorMessage(null);
    try {
      const [venueResult, layoutsResult] = await Promise.all([
        supabase
          .from('venues')
          .select('id, name, description')
          .eq('id', venueId)
          .maybeSingle(),
        supabase
          .from('layout_versions')
          .select('id, name, status, revision, published_at')
          .eq('venue_id', venueId)
          .order('revision', { ascending: false }),
      ]);

      if (venueResult.error) throw venueResult.error;
      if (layoutsResult.error) throw layoutsResult.error;
      if (!venueResult.data) {
        setErrorMessage('This venue could not be found or is not available to your account.');
        return;
      }

      const nextLayouts = (layoutsResult.data ?? []) as LayoutVersion[];
      const nextSelectedId = preferredLayoutId && nextLayouts.some((layout) => layout.id === preferredLayoutId)
        ? preferredLayoutId
        : nextLayouts.some((layout) => layout.id === selectedLayoutId)
        ? selectedLayoutId
        : nextLayouts[0]?.id ?? null;
      setVenue(venueResult.data as Venue);
      setLayouts(nextLayouts);
      setSelectedLayoutId(nextSelectedId);
      if (nextSelectedId) await loadElements(nextSelectedId);
      else {
        setElements([]);
        setSeats([]);
      }
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to load this venue. Try again.');
    } finally {
      setLoading(false);
    }
  }, [loadElements, selectedLayoutId, venueId]);

  useEffect(() => {
    void loadWorkspace();
  }, [loadWorkspace]);

  if (!sessionLoading && !session) {
    return <Redirect href="/sign-in" />;
  }

  const createLayout = async () => {
    if (!venueId || !layoutName.trim()) {
      setErrorMessage('Give the layout a name before creating it.');
      return;
    }
    setSaving(true);
    setErrorMessage(null);
    try {
      const { data, error } = await supabase.rpc('create_layout_version', {
        p_venue_id: venueId,
        p_name: layoutName.trim(),
      });
      if (error) throw error;
      const created = data as LayoutVersion;
      setLayoutName('');
      setSelectedLayoutId(created.id);
      await loadWorkspace(created.id);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to create the layout. Try again.');
    } finally {
      setSaving(false);
    }
  };

  const publishLayout = async () => {
    if (!selectedLayoutId) return;
    setSaving(true);
    setErrorMessage(null);
    try {
      const { error } = await supabase.rpc('publish_layout_version', {
        p_layout_version_id: selectedLayoutId,
      });
      if (error) throw error;
      await loadWorkspace();
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to publish the layout. Try again.');
    } finally {
      setSaving(false);
    }
  };

  const createElement = async () => {
    if (!selectedLayout || selectedLayout.status !== 'draft') {
      setErrorMessage('Select a draft layout before adding elements.');
      return;
    }
    if (!elementType.trim()) {
      setErrorMessage('Give the element a type before adding it.');
      return;
    }
    const parsedCapacity = Number(capacity);
    if (trackingMode === 'numerical' && (!capacity.trim() || !Number.isInteger(parsedCapacity) || parsedCapacity < 1)) {
      setErrorMessage('Numerical elements need a positive whole-number capacity.');
      return;
    }

    setSaving(true);
    setErrorMessage(null);
    try {
      const { error } = await supabase.rpc('create_layout_element', {
        p_layout_version_id: selectedLayout.id,
        p_element_type: elementType.trim(),
        p_tracking_mode: trackingMode,
        p_capacity: trackingMode === 'numerical' ? parsedCapacity : null,
        p_parent_id: null,
        p_name: elementName.trim() || null,
      });
      if (error) throw error;
      setElementName('');
      setCapacity('');
      await loadElements(selectedLayout.id);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to add the element. Try again.');
    } finally {
      setSaving(false);
    }
  };

  const createSeat = async (element: LayoutElement) => {
    if (!selectedLayout || selectedLayout.status !== 'draft') return;
    const existingSeats = seats.filter((seat) => seat.element_id === element.id);
    setSaving(true);
    setErrorMessage(null);
    try {
      const { error } = await supabase.rpc('create_layout_seat', {
        p_layout_version_id: selectedLayout.id,
        p_element_id: element.id,
        p_label: `Seat ${existingSeats.length + 1}`,
      });
      if (error) throw error;
      await loadElements(selectedLayout.id);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to add the seat. Try again.');
    } finally {
      setSaving(false);
    }
  };

  const createEvent = async () => {
    if (!selectedLayout || selectedLayout.status !== 'published') {
      setErrorMessage('Publish the layout before creating an event.');
      return;
    }
    setSaving(true);
    setErrorMessage(null);
    try {
      const { error } = await supabase.rpc('create_event_from_layout', {
        p_source_layout_version_id: selectedLayout.id,
        p_start_at: null,
        p_end_at: null,
      });
      if (error) throw error;
      router.push('/(tabs)/events' as unknown as Href);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to create the event. Try again.');
    } finally {
      setSaving(false);
    }
  };

  return (
    <ScrollView contentContainerStyle={styles.content}>
      <Pressable onPress={() => router.back()} style={styles.backButton}>
        <Text style={styles.backText}>← Back to venues</Text>
      </Pressable>
      <Text style={styles.eyebrow}>LAYOUT EDITOR</Text>
      <Text style={styles.title}>{venue?.name ?? 'Venue layout'}</Text>
      {venue?.description ? <Text style={styles.subtitle}>{venue.description}</Text> : null}

      {errorMessage ? <Text style={styles.error}>{errorMessage}</Text> : null}
      {loading ? <Text style={styles.muted}>Loading layout workspace…</Text> : null}

      <View style={styles.card}>
        <Text style={styles.cardTitle}>Create a draft layout</Text>
        <TextInput
          onChangeText={setLayoutName}
          placeholder="Layout name"
          placeholderTextColor="#6b7280"
          style={styles.input}
          value={layoutName}
        />
        <Pressable disabled={saving} onPress={createLayout} style={({ pressed }) => [styles.primaryButton, pressed && styles.pressed, saving && styles.disabled]}>
          <Text style={styles.primaryButtonText}>{saving ? 'Saving…' : 'Create draft layout'}</Text>
        </Pressable>
      </View>

      <Text style={styles.sectionTitle}>Layout versions</Text>
      {layouts.map((layout) => (
        <Pressable
          key={layout.id}
          onPress={() => {
            setSelectedLayoutId(layout.id);
            void loadElements(layout.id);
          }}
          style={[styles.layoutRow, selectedLayoutId === layout.id && styles.selectedRow]}
        >
          <Text style={styles.layoutName}>{layout.name || `Revision ${layout.revision}`}</Text>
          <Text style={styles.muted}>{layout.status === 'draft' ? 'Draft' : 'Published'}</Text>
        </Pressable>
      ))}

      {selectedLayout ? (
        <View style={styles.card}>
          <Text style={styles.cardTitle}>{selectedLayout.name || 'Selected layout'}</Text>
          <Text style={styles.muted}>
            {selectedLayout.status === 'draft' ? 'Draft layouts can be edited.' : 'Published layouts are locked.'}
          </Text>
          {selectedLayout.status === 'draft' ? (
            <>
              <TextInput onChangeText={setElementName} placeholder="Element name (optional)" placeholderTextColor="#6b7280" style={styles.input} value={elementName} />
              <TextInput onChangeText={setElementType} placeholder="Element type" placeholderTextColor="#6b7280" style={styles.input} value={elementType} />
              <View style={styles.modeRow}>
                {trackingModes.map((mode) => (
                  <Pressable key={mode} onPress={() => setTrackingMode(mode)} style={[styles.modeButton, trackingMode === mode && styles.modeButtonSelected]}>
                    <Text style={trackingMode === mode ? styles.modeTextSelected : styles.modeText}>{mode}</Text>
                  </Pressable>
                ))}
              </View>
              {trackingMode === 'numerical' ? <TextInput keyboardType="number-pad" onChangeText={setCapacity} placeholder="Capacity" placeholderTextColor="#6b7280" style={styles.input} value={capacity} /> : null}
              <Pressable disabled={saving} onPress={createElement} style={({ pressed }) => [styles.primaryButton, pressed && styles.pressed, saving && styles.disabled]}>
                <Text style={styles.primaryButtonText}>Add root element</Text>
              </Pressable>
              <Pressable disabled={saving} onPress={publishLayout} style={styles.secondaryButton}>
                <Text style={styles.secondaryButtonText}>Publish this layout</Text>
              </Pressable>
            </>
          ) : (
            <Pressable disabled={saving} onPress={createEvent} style={styles.primaryButton}>
              <Text style={styles.primaryButtonText}>Create event from this layout</Text>
            </Pressable>
          )}
        </View>
      ) : null}

      <Text style={styles.sectionTitle}>Elements</Text>
      {elements.length === 0 ? <Text style={styles.muted}>No elements in this layout yet.</Text> : null}
      {elements.map((element) => (
        <View key={element.id} style={styles.elementRow}>
          <Text style={styles.elementName}>{element.name || element.element_type}</Text>
          <Text style={styles.muted}>
            {element.tracking_mode}{element.capacity ? ` · capacity ${element.capacity}` : ''} · depth {element.depth} · {seats.filter((seat) => seat.element_id === element.id).length} seats
          </Text>
          {element.tracking_mode === 'individual' && selectedLayout?.status === 'draft' ? (
            <Pressable disabled={saving} onPress={() => void createSeat(element)} style={styles.seatButton}>
              <Text style={styles.seatButtonText}>Add seat</Text>
            </Pressable>
          ) : null}
          {seats.filter((seat) => seat.element_id === element.id).map((seat) => (
            <Text key={seat.id} style={styles.muted}>{seat.label || 'Unnamed seat'}</Text>
          ))}
        </View>
      ))}
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  content: { gap: 16, padding: 24, paddingBottom: 48 },
  backButton: { alignSelf: 'flex-start', paddingVertical: 4 },
  backText: { color: '#2563eb', fontSize: 15, fontWeight: '600' },
  eyebrow: { fontSize: 12, fontWeight: '700', letterSpacing: 1.5, opacity: 0.65 },
  title: { fontSize: 32, fontWeight: '800' },
  subtitle: { fontSize: 16, lineHeight: 24, opacity: 0.75 },
  card: { borderColor: '#d1d5db', borderRadius: 16, borderWidth: 1, gap: 12, padding: 16 },
  cardTitle: { fontSize: 18, fontWeight: '700' },
  sectionTitle: { fontSize: 20, fontWeight: '700', marginTop: 8 },
  input: { backgroundColor: '#f3f4f6', borderRadius: 10, fontSize: 16, paddingHorizontal: 14, paddingVertical: 12 },
  primaryButton: { alignItems: 'center', backgroundColor: '#2563eb', borderRadius: 10, minHeight: 48, justifyContent: 'center', paddingHorizontal: 16 },
  primaryButtonText: { color: '#fff', fontSize: 15, fontWeight: '700' },
  secondaryButton: { alignItems: 'center', borderColor: '#2563eb', borderRadius: 10, borderWidth: 1, minHeight: 48, justifyContent: 'center', paddingHorizontal: 16 },
  secondaryButtonText: { color: '#2563eb', fontSize: 15, fontWeight: '700' },
  layoutRow: { borderBottomColor: '#e5e7eb', borderBottomWidth: 1, gap: 4, padding: 14 },
  selectedRow: { backgroundColor: '#eff6ff', borderColor: '#93c5fd', borderRadius: 10, borderWidth: 1 },
  layoutName: { fontSize: 17, fontWeight: '700' },
  modeRow: { flexDirection: 'row', gap: 8 },
  modeButton: { borderColor: '#d1d5db', borderRadius: 8, borderWidth: 1, flex: 1, padding: 10 },
  modeButtonSelected: { backgroundColor: '#dbeafe', borderColor: '#2563eb' },
  modeText: { fontSize: 13, textAlign: 'center' },
  modeTextSelected: { color: '#1d4ed8', fontSize: 13, fontWeight: '700', textAlign: 'center' },
  elementRow: { borderBottomColor: '#e5e7eb', borderBottomWidth: 1, gap: 4, paddingBottom: 12, paddingTop: 4 },
  elementName: { fontSize: 16, fontWeight: '700' },
  seatButton: { alignSelf: 'flex-start', borderColor: '#2563eb', borderRadius: 8, borderWidth: 1, marginTop: 4, paddingHorizontal: 10, paddingVertical: 7 },
  seatButtonText: { color: '#2563eb', fontSize: 13, fontWeight: '700' },
  muted: { fontSize: 14, lineHeight: 20, opacity: 0.7 },
  error: { color: '#dc2626', lineHeight: 20 },
  pressed: { opacity: 0.8 },
  disabled: { opacity: 0.5 },
});
