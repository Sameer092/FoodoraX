import React, { useState } from 'react';
import { View, Text, StyleSheet, TouchableOpacity, Alert, ScrollView, KeyboardAvoidingView, Platform } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { connect } from 'react-redux';
import { Formik } from 'formik';
import * as Yup from 'yup';
import Icon from '@expo/vector-icons/Ionicons';
import { showMessage } from 'react-native-flash-message';
import colors from '@colors';
import { Bold, Regular } from '@fonts';
import { wp, hp } from '@utils/utilities';
import { MIN_PASSWORD_LENGTH } from '@config/constant';
import { Button, TextField } from '@components/common';
import * as AuthActions from '@store/Auth/actions';

const emailSchema = Yup.object().shape({
  email: Yup.string().email('Invalid email').required('Required'),
});

const resetSchema = Yup.object().shape({
  code: Yup.string().matches(/^\d{6,10}$/, 'Enter the code from the email').required('Required'),
  password: Yup.string().min(MIN_PASSWORD_LENGTH, `Min ${MIN_PASSWORD_LENGTH} characters`).required('Required'),
  confirm: Yup.string().oneOf([Yup.ref('password')], "Passwords don't match").required('Required'),
});

let enhancer = connect(null, { ...AuthActions });

// Two steps on one screen: ask for the email, then enter the code from the
// email together with the new password.
function ForgotPassword({ navigation, forgotPassword, resetPassword }) {
  const [email, setEmail] = useState('');
  const [busy, setBusy] = useState(false);

  const sendCode = async (values) => {
    setBusy(true);
    try {
      await forgotPassword(values.email);
      setEmail(values.email.trim());
    } catch (e) {
      Alert.alert('Error', e.message || 'Failed to send the reset email');
    } finally {
      setBusy(false);
    }
  };

  const submitReset = async (values) => {
    setBusy(true);
    try {
      // A correct code signs the user in, so the app moves on by itself.
      await resetPassword(email, values.code, values.password);
      showMessage({ message: 'Password updated', type: 'success' });
    } catch (e) {
      Alert.alert('Could not reset password', e.message || 'Check the code and try again.');
      setBusy(false);
    }
  };

  return (
    <SafeAreaView style={styles.safe}>
      <KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={{ flex: 1 }}>
        <ScrollView contentContainerStyle={styles.container} keyboardShouldPersistTaps="handled">
          <TouchableOpacity onPress={() => navigation.goBack()} style={styles.back}>
            <Icon name="arrow-back" size={wp(6)} color={colors.txtDark} />
          </TouchableOpacity>

          <View style={styles.iconCircle}>
            <Icon name="lock-open-outline" size={wp(11)} color={colors.primary} />
          </View>

          {email ? (
            <>
              <Text style={styles.title}>Enter the code</Text>
              <Text style={styles.subtitle}>If an account exists for {email}, we sent it a code. Type it here and choose a new password.</Text>
              <Formik initialValues={{ code: '', password: '', confirm: '' }} validationSchema={resetSchema} onSubmit={submitReset}>
                {({ handleChange, handleSubmit, values, errors, touched }) => (
                  <View>
                    <TextField label="Code from email" value={values.code} onChangeText={handleChange('code')} icon="keypad-outline" keyboardType="number-pad" error={touched.code && errors.code} />
                    <TextField label="New Password" value={values.password} onChangeText={handleChange('password')} password icon="lock-closed-outline" error={touched.password && errors.password} />
                    <TextField label="Confirm New Password" value={values.confirm} onChangeText={handleChange('confirm')} password icon="lock-closed-outline" error={touched.confirm && errors.confirm} />
                    <Button label="Set New Password" onPress={handleSubmit} loading={busy} buttonStyle={{ marginTop: hp(1) }} />
                  </View>
                )}
              </Formik>
              <TouchableOpacity onPress={() => setEmail('')} disabled={busy}>
                <Text style={styles.link}>Use a different email or send again</Text>
              </TouchableOpacity>
            </>
          ) : (
            <>
              <Text style={styles.title}>Forgot Password?</Text>
              <Text style={styles.subtitle}>Enter your email and we'll send you a code to reset it.</Text>
              <Formik initialValues={{ email: '' }} validationSchema={emailSchema} onSubmit={sendCode}>
                {({ handleChange, handleSubmit, values, errors, touched }) => (
                  <View>
                    <TextField label="Email Address" value={values.email} onChangeText={handleChange('email')} icon="mail-outline" keyboardType="email-address" autoCapitalize="none" error={touched.email && errors.email} />
                    <Button label="Send Code" onPress={handleSubmit} loading={busy} buttonStyle={{ marginTop: hp(1) }} />
                  </View>
                )}
              </Formik>
            </>
          )}
        </ScrollView>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

export default enhancer(ForgotPassword);

const styles = StyleSheet.create({
  safe: {
    flex: 1,
    backgroundColor: colors.white
  },
  container: {
    flexGrow: 1,
    padding: wp(6)
  },
  back: {
    marginBottom: hp(4),
    alignSelf: 'flex-start'
  },
  iconCircle: {
    width: wp(24),
    height: wp(24),
    borderRadius: wp(12),
    backgroundColor: colors.primarySoft,
    alignItems: 'center',
    justifyContent: 'center',
    alignSelf: 'center',
    marginBottom: hp(3)
  },
  title: {
    fontWeight: Bold,
    fontSize: wp(6),
    color: colors.txtDark,
    textAlign: 'center',
    marginBottom: hp(1)
  },
  subtitle: {
    fontWeight: Regular,
    fontSize: wp(3.6),
    color: colors.txtSecondary,
    textAlign: 'center',
    marginBottom: hp(4)
  },
  link: {
    fontWeight: Regular,
    fontSize: wp(3.5),
    color: colors.primary,
    textAlign: 'center',
    marginTop: hp(2.5)
  }
});
