import AsyncStorage from '@react-native-async-storage/async-storage';
import storage, { CHUNK_SIZE, splitIntoChunks } from '@library/secureStorage';

// In-memory stand-ins for the two native stores, so the splitting and
// joining logic runs for real.
const mockSecure = new Map();
jest.mock('expo-secure-store', () => ({
  getItemAsync: jest.fn(async (k) => (mockSecure.has(k) ? mockSecure.get(k) : null)),
  setItemAsync: jest.fn(async (k, v) => {
    if (v.length > 2048) throw new Error('value too large for SecureStore');
    mockSecure.set(k, v);
  }),
  deleteItemAsync: jest.fn(async (k) => { mockSecure.delete(k); }),
}));

const mockPlain = new Map();
jest.mock('@react-native-async-storage/async-storage', () => ({
  getItem: jest.fn(async (k) => (mockPlain.has(k) ? mockPlain.get(k) : null)),
  setItem: jest.fn(async (k, v) => { mockPlain.set(k, v); }),
  removeItem: jest.fn(async (k) => { mockPlain.delete(k); }),
}));

const KEY = 'sb-project-auth-token';
const session = (size) => JSON.stringify({ access_token: 'a'.repeat(size), user: { name: 'Zoë' } });

beforeEach(() => {
  mockSecure.clear();
  mockPlain.clear();
});

describe('splitIntoChunks', () => {
  it('splits on the chunk size and keeps every character', () => {
    const value = 'x'.repeat(CHUNK_SIZE * 2 + 5);
    const chunks = splitIntoChunks(value);
    expect(chunks.map((c) => c.length)).toEqual([CHUNK_SIZE, CHUNK_SIZE, 5]);
    expect(chunks.join('')).toBe(value);
  });

  it('returns no chunks for an empty string', () => {
    expect(splitIntoChunks('')).toEqual([]);
  });
});

describe('secure session storage', () => {
  it('returns null when nothing is stored', async () => {
    expect(await storage.getItem(KEY)).toBeNull();
  });

  it('stores a value larger than the SecureStore limit and reads it back unchanged', async () => {
    const value = session(5000);
    await storage.setItem(KEY, value);
    expect(await storage.getItem(KEY)).toBe(value);
    expect(mockPlain.size).toBe(0);
  });

  it('removes left-over parts when a shorter value replaces a longer one', async () => {
    await storage.setItem(KEY, session(5000));
    const short = session(10);
    await storage.setItem(KEY, short);
    expect(await storage.getItem(KEY)).toBe(short);
    expect([...mockSecure.keys()].sort()).toEqual([`${KEY}.0`, `${KEY}.count`]);
  });

  it('removes every part on sign-out', async () => {
    await storage.setItem(KEY, session(3000));
    await storage.removeItem(KEY);
    expect(mockSecure.size).toBe(0);
    expect(await storage.getItem(KEY)).toBeNull();
  });

  it('treats a missing part as no session instead of returning a broken one', async () => {
    await storage.setItem(KEY, session(3000));
    mockSecure.delete(`${KEY}.1`);
    expect(await storage.getItem(KEY)).toBeNull();
  });

  it('moves a session saved by an older app version out of AsyncStorage', async () => {
    const value = session(3000);
    mockPlain.set(KEY, value);
    expect(await storage.getItem(KEY)).toBe(value);
    expect(mockPlain.has(KEY)).toBe(false);
    expect(await storage.getItem(KEY)).toBe(value);
    expect(AsyncStorage.removeItem).toHaveBeenCalledWith(KEY);
  });
});
