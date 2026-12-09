import * as SecureStore from 'expo-secure-store';
import AsyncStorage from '@react-native-async-storage/async-storage';

// Storage adapter for the Supabase session.
//
// The session (access + refresh token) used to sit in AsyncStorage, which
// is a plain file on the device. SecureStore keeps it in the iOS Keychain /
// Android Keystore instead. SecureStore limits one value to about 2 KB and
// a session is larger, so the value is split into numbered parts:
//   <key>.count = "3", <key>.0, <key>.1, <key>.2
//
// 600 characters per part stays under the limit even if every character
// needs three bytes.
export const CHUNK_SIZE = 600;

const countKey = (key) => `${key}.count`;
const partKey = (key, index) => `${key}.${index}`;

export function splitIntoChunks(value, size = CHUNK_SIZE) {
  const chunks = [];
  for (let i = 0; i < value.length; i += size) chunks.push(value.slice(i, i + size));
  return chunks;
}

async function readCount(key) {
  const raw = await SecureStore.getItemAsync(countKey(key));
  const count = raw ? parseInt(raw, 10) : 0;
  return Number.isFinite(count) && count > 0 ? count : 0;
}

async function removeParts(key, from, to) {
  for (let i = from; i < to; i += 1) await SecureStore.deleteItemAsync(partKey(key, i));
}

export async function setItem(key, value) {
  const previous = await readCount(key);
  const chunks = splitIntoChunks(value);
  // Drop the count first: a crash half-way leaves "no session", never a
  // session stitched together from old and new parts.
  await SecureStore.deleteItemAsync(countKey(key));
  for (let i = 0; i < chunks.length; i += 1) await SecureStore.setItemAsync(partKey(key, i), chunks[i]);
  await SecureStore.setItemAsync(countKey(key), String(chunks.length));
  await removeParts(key, chunks.length, previous);
}

export async function removeItem(key) {
  const previous = await readCount(key);
  await SecureStore.deleteItemAsync(countKey(key));
  await removeParts(key, 0, previous);
  await AsyncStorage.removeItem(key);
}

export async function getItem(key) {
  const count = await readCount(key);
  if (count) {
    const parts = [];
    for (let i = 0; i < count; i += 1) {
      const part = await SecureStore.getItemAsync(partKey(key, i));
      if (part == null) return null;
      parts.push(part);
    }
    return parts.join('');
  }

  // One-time move for people who signed in before this change, so the
  // update does not sign them out.
  const legacy = await AsyncStorage.getItem(key);
  if (legacy != null) {
    await setItem(key, legacy);
    await AsyncStorage.removeItem(key);
  }
  return legacy;
}

export default { getItem, setItem, removeItem };
