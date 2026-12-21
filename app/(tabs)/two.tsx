import { Pressable, StyleSheet } from 'react-native';

import { Text, View } from '@/components/Themed';
import { supabase } from '@/lib/supabase';
import { useSession } from '@/providers/SessionProvider';

export default function TabTwoScreen() {
  const { session } = useSession();

  return (
    <View style={styles.container}>
      <Text style={styles.title}>Account</Text>
      <View style={styles.separator} lightColor="#eee" darkColor="rgba(255,255,255,0.1)" />
      <Text style={styles.email}>{session?.user.email ?? 'Signed-in user'}</Text>
      <Text style={styles.description}>
        Your account session is stored securely on native devices and persisted between app launches.
      </Text>
      <Pressable onPress={() => void supabase.auth.signOut()} style={styles.signOut}>
        <Text style={styles.signOutText}>Sign out</Text>
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
  title: {
    fontSize: 28,
    fontWeight: '800',
  },
  separator: {
    marginVertical: 30,
    height: 1,
    width: '80%',
  },
  email: { fontSize: 17, fontWeight: '600' },
  description: { fontSize: 15, lineHeight: 22, maxWidth: 320, opacity: 0.75, textAlign: 'center' },
  signOut: { backgroundColor: '#dc2626', borderRadius: 10, marginTop: 12, paddingHorizontal: 22, paddingVertical: 14 },
  signOutText: { color: '#fff', fontWeight: '700' },
});
