import { supabase } from '@library/supabase';

export async function signIn({ email, password }) {
  const { data, error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
  if (error) throw error;
  return data;
}

const splitCuisine = (text) => (text || '').split(',').map((c) => c.trim()).filter(Boolean);

// The role and the restaurant / vehicle details travel as sign-up metadata.
// The database trigger handle_new_user() reads them, accepts only the three
// public roles and creates the profile rows. That also works when email
// confirmation is on and there is no session yet to insert rows with.
export async function signUp({ email, password, full_name, phone, role, restaurant, rider }) {
  const metadata = { full_name, phone, role };
  if (role === 'restaurant_owner' && restaurant) {
    metadata.restaurant_name = restaurant.restaurant_name;
    metadata.restaurant_cuisine = restaurant.cuisine_type;
    metadata.restaurant_address = restaurant.address;
    metadata.restaurant_city = restaurant.city;
  }
  if (role === 'rider' && rider) {
    metadata.vehicle_type = rider.vehicle_type;
    metadata.vehicle_number = rider.vehicle_number;
    metadata.license_number = rider.license_number;
  }

  const { data, error } = await supabase.auth.signUp({
    email: email.trim(),
    password,
    options: { data: metadata },
  });
  if (error) throw error;

  if (data.session && data.user) await finishSignUp(data.user.id, { role, restaurant, rider });
  return data;
}

// Only needed on a project where migration 016 is not applied yet: the old
// sign-up trigger ignores the restaurant and vehicle details. After 016 the
// rows already exist and nothing is written here.
async function finishSignUp(userId, { role, restaurant, rider }) {
  if (role === 'restaurant_owner' && restaurant) {
    const { data: existing } = await supabase.from('restaurants').select('id').eq('owner_id', userId).limit(1);
    if (existing && existing.length) return;
    const { data: created } = await supabase
      .from('restaurants')
      .insert({
        owner_id: userId,
        name: restaurant.restaurant_name,
        cuisine_type: splitCuisine(restaurant.cuisine_type),
        address: restaurant.address,
        city: restaurant.city,
      })
      .select()
      .single();
    if (created) {
      await supabase.from('menu_categories').insert({ restaurant_id: created.id, name: 'Main Menu', sort_order: 0 });
    }
  }

  if (role === 'rider' && rider) {
    const { data: row } = await supabase.from('riders').select('vehicle_number, license_number').eq('id', userId).maybeSingle();
    if (row && !row.vehicle_number && !row.license_number) {
      await supabase
        .from('riders')
        .update({ vehicle_type: rider.vehicle_type, vehicle_number: rider.vehicle_number, license_number: rider.license_number })
        .eq('id', userId);
    }
  }
}

// Email confirmation with the 6-digit code from the email.
export async function confirmSignUp(email, code) {
  const { data, error } = await supabase.auth.verifyOtp({ email: email.trim(), token: code.trim(), type: 'signup' });
  if (error) throw error;
  return data;
}

export async function resendSignUpCode(email) {
  const { error } = await supabase.auth.resend({ type: 'signup', email: email.trim() });
  if (error) throw error;
}

export async function signOut() {
  const { error } = await supabase.auth.signOut();
  if (error) throw error;
}

export async function getSession() {
  const { data } = await supabase.auth.getSession();
  return data.session;
}

export async function getCurrentUser() {
  const { data: auth } = await supabase.auth.getUser();
  const authUser = auth?.user;
  if (!authUser) return null;

  const { data, error } = await supabase.from('users').select('*').eq('id', authUser.id).maybeSingle();
  if (error) throw error;
  if (data) return data;

  // The profile row is created by the sign-up trigger. If it is missing
  // (account made before the trigger existed) create a plain one. The role
  // is never taken from user metadata: the user can edit that themselves.
  const meta = authUser.user_metadata || {};
  const { data: created, error: insertError } = await supabase
    .from('users')
    .insert({ id: authUser.id, email: authUser.email, full_name: meta.full_name || 'User', phone: meta.phone || null })
    .select()
    .single();
  if (insertError) throw insertError;
  return created;
}

// Password reset, step 1: Supabase emails a 6-digit code.
export async function forgotPassword(email) {
  const { error } = await supabase.auth.resetPasswordForEmail(email.trim());
  if (error) throw error;
}

// Step 2: the code proves the person owns the mailbox, then the password is
// changed. No link is opened, so no token arrives through a URL that some
// other app or page could have crafted.
export async function resetPassword(email, code, newPassword) {
  const { error: verifyError } = await supabase.auth.verifyOtp({ email: email.trim(), token: code.trim(), type: 'recovery' });
  if (verifyError) throw verifyError;
  const { error } = await supabase.auth.updateUser({ password: newPassword });
  if (error) {
    // The code was right, so the session exists, but the password is unchanged.
    throw new Error(`You are signed in, but the password was not changed: ${error.message}`);
  }
}

// Only the fields a person may edit about themselves. Role, email and
// account status are also refused by the database.
export async function updateProfile(userId, { full_name, phone }) {
  const { data, error } = await supabase
    .from('users')
    .update({ full_name: (full_name || '').trim(), phone: (phone || '').trim() || null })
    .eq('id', userId)
    .select()
    .single();
  if (error) throw error;
  return data;
}

export function onAuthStateChange(callback) {
  return supabase.auth.onAuthStateChange(callback);
}
