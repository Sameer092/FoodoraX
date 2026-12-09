import 'react-native-url-polyfill/auto';
import { AppState } from 'react-native';
import { createClient } from '@supabase/supabase-js';
import secureStorage from '@library/secureStorage';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from '@src/config/constant';

if (!SUPABASE_URL || !SUPABASE_ANON_KEY) {
  // Fail at start with a clear message instead of timing out on every
  // request to a placeholder address.
  throw new Error(
    'Missing EXPO_PUBLIC_SUPABASE_URL or EXPO_PUBLIC_SUPABASE_ANON_KEY. Copy .env.example to .env, fill in both values and restart Expo.',
  );
}

export const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
  auth: {
    // Keychain / Keystore, not plain AsyncStorage.
    storage: secureStorage,
    autoRefreshToken: true,
    persistSession: true,
    detectSessionInUrl: false,
  },
  realtime: {
    params: { eventsPerSecond: 10 },
  },
});

AppState.addEventListener('change', (state) => {
  if (state === 'active') supabase.auth.startAutoRefresh();
  else supabase.auth.stopAutoRefresh();
});

supabase.auth.startAutoRefresh();

export const removeChannel = (channel) => {
  if (channel) supabase.removeChannel(channel);
};

// PostgREST answers PGRST202 when a function does not exist. It means
// migration 016 has not been applied to this project yet.
export const isMissingFunction = (error) => !!error && error.code === 'PGRST202';
