import { Redirect } from 'expo-router';
import { useState } from 'react';
import {
  ActivityIndicator,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  TextInput,
} from 'react-native';

import { Text, View, useThemeColor } from '@/components/Themed';
import { supabase, supabaseConfigError } from '@/lib/supabase';
import { useSession } from '@/providers/SessionProvider';

export default function SignInScreen() {
  const { session, loading: sessionLoading } = useSession();
  const [mode, setMode] = useState<'sign-in' | 'sign-up'>('sign-in');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [working, setWorking] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);
  const [successMessage, setSuccessMessage] = useState<string | null>(null);
  const inputText = useThemeColor({ light: '#111827', dark: '#f9fafb' }, 'text');
  const inputBackground = useThemeColor({ light: '#f3f4f6', dark: '#1f2937' }, 'background');

  if (!sessionLoading && session) {
    return <Redirect href="/(tabs)" />;
  }

  const submit = async () => {
    setErrorMessage(null);
    setSuccessMessage(null);

    if (!email.trim() || password.length < 6) {
      setErrorMessage('Enter an email address and a password with at least 6 characters.');
      return;
    }

    setWorking(true);
    try {
      const result = mode === 'sign-in'
        ? await supabase.auth.signInWithPassword({ email: email.trim(), password })
        : await supabase.auth.signUp({ email: email.trim(), password });

      if (result.error) {
        setErrorMessage(result.error.message);
        return;
      }

      if (mode === 'sign-up' && !result.data.session) {
        setSuccessMessage('Account created. Check your email if confirmation is enabled locally.');
      } else if (mode === 'sign-up') {
        setSuccessMessage('Account created and signed in.');
      }
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : 'Unable to contact Supabase. Try again.');
    } finally {
      setWorking(false);
    }
  };

  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === 'ios' ? 'padding' : undefined}
      style={styles.screen}
    >
      <ScrollView contentContainerStyle={styles.content} keyboardShouldPersistTaps="handled">
        <Text style={styles.eyebrow}>SEATING ARRANGEMENTS</Text>
        <Text style={styles.title}>{mode === 'sign-in' ? 'Welcome back' : 'Create your account'}</Text>
        <Text style={styles.subtitle}>
          Sign in to manage venues, layouts, and event seating from one place.
        </Text>

        {supabaseConfigError ? (
          <View style={styles.notice}>
            <Text style={styles.noticeText}>{supabaseConfigError}</Text>
          </View>
        ) : null}

        <TextInput
          autoCapitalize="none"
          autoComplete="email"
          keyboardType="email-address"
          onChangeText={setEmail}
          placeholder="Email address"
          placeholderTextColor="#6b7280"
          style={[styles.input, { color: inputText, backgroundColor: inputBackground }]}
          textContentType="emailAddress"
          value={email}
        />
        <TextInput
          autoCapitalize="none"
          autoComplete="password"
          onChangeText={setPassword}
          placeholder="Password"
          placeholderTextColor="#6b7280"
          secureTextEntry
          style={[styles.input, { color: inputText, backgroundColor: inputBackground }]}
          textContentType="password"
          value={password}
        />

        {errorMessage ? <Text style={styles.error}>{errorMessage}</Text> : null}
        {successMessage ? <Text style={styles.success}>{successMessage}</Text> : null}

        <Pressable
          accessibilityRole="button"
          disabled={working || Boolean(supabaseConfigError)}
          onPress={submit}
          style={({ pressed }) => [styles.primaryButton, pressed && styles.pressed, (working || supabaseConfigError) && styles.disabled]}
        >
          {working ? <ActivityIndicator color="#ffffff" /> : <Text style={styles.primaryButtonText}>{mode === 'sign-in' ? 'Sign in' : 'Create account'}</Text>}
        </Pressable>

        <Pressable
          accessibilityRole="button"
          disabled={working}
          onPress={() => {
            setMode(mode === 'sign-in' ? 'sign-up' : 'sign-in');
            setErrorMessage(null);
            setSuccessMessage(null);
          }}
          style={styles.secondaryButton}
        >
          <Text style={styles.secondaryButtonText}>
            {mode === 'sign-in' ? 'Need an account? Sign up' : 'Already have an account? Sign in'}
          </Text>
        </Pressable>
      </ScrollView>
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  content: { flexGrow: 1, justifyContent: 'center', padding: 28, gap: 16 },
  eyebrow: { fontSize: 12, fontWeight: '700', letterSpacing: 1.5, opacity: 0.65 },
  title: { fontSize: 32, fontWeight: '800', marginTop: 4 },
  subtitle: { fontSize: 16, lineHeight: 24, opacity: 0.75, marginBottom: 12 },
  input: { borderRadius: 12, fontSize: 16, paddingHorizontal: 16, paddingVertical: 14 },
  notice: { backgroundColor: '#fff7ed', borderColor: '#fdba74', borderRadius: 12, borderWidth: 1, padding: 12 },
  noticeText: { color: '#9a3412', lineHeight: 20 },
  error: { color: '#dc2626', lineHeight: 20 },
  success: { color: '#15803d', lineHeight: 20 },
  primaryButton: { alignItems: 'center', backgroundColor: '#2563eb', borderRadius: 12, minHeight: 52, justifyContent: 'center', paddingHorizontal: 16 },
  primaryButtonText: { color: '#ffffff', fontSize: 16, fontWeight: '700' },
  secondaryButton: { alignItems: 'center', padding: 12 },
  secondaryButtonText: { color: '#2563eb', fontSize: 15, fontWeight: '600' },
  pressed: { opacity: 0.8 },
  disabled: { opacity: 0.5 },
});
