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
import { Button, TextField } from '@components/common';
import * as AuthActions from '@store/Auth/actions';

const schema = Yup.object().shape({
  code: Yup.string().matches(/^\d{6,10}$/, 'Enter the code from the email').required('Required'),
});

let enhancer = connect(null, { ...AuthActions });

// Shown after sign-up when the project requires email confirmation.
function ConfirmEmail({ navigation, route, confirmSignUp, resendSignUpCode }) {
  const { email } = route.params;
  const [busy, setBusy] = useState(false);

  const submit = async (values) => {
    setBusy(true);
    try {
      // A correct code signs the user in, so the app moves on by itself.
      await confirmSignUp(email, values.code);
    } catch (e) {
      Alert.alert('Could not confirm', e.message || 'Check the code and try again.');
      setBusy(false);
    }
  };

  const resend = async () => {
    try {
      await resendSignUpCode(email);
      showMessage({ message: 'A new code is on its way', type: 'success' });
    } catch (e) {
      Alert.alert('Error', e.message || 'Could not send a new code. Try again in a minute.');
    }
  };

  return (
    <SafeAreaView style={styles.safe}>
      <KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={{ flex: 1 }}>
        <ScrollView contentContainerStyle={styles.container} keyboardShouldPersistTaps="handled">
          <TouchableOpacity onPress={() => navigation.navigate('Login')} style={styles.back}>
            <Icon name="arrow-back" size={wp(6)} color={colors.txtDark} />
          </TouchableOpacity>

          <View style={styles.iconCircle}>
            <Icon name="mail-open-outline" size={wp(11)} color={colors.primary} />
          </View>
          <Text style={styles.title}>Confirm your email</Text>
          <Text style={styles.subtitle}>We sent a code to {email}. Type it here to finish creating your account.</Text>

          <Formik initialValues={{ code: '' }} validationSchema={schema} onSubmit={submit}>
            {({ handleChange, handleSubmit, values, errors, touched }) => (
              <View>
                <TextField label="Code from email" value={values.code} onChangeText={handleChange('code')} icon="keypad-outline" keyboardType="number-pad" error={touched.code && errors.code} />
                <Button label="Confirm" onPress={handleSubmit} loading={busy} buttonStyle={{ marginTop: hp(1) }} />
              </View>
            )}
          </Formik>

          <TouchableOpacity onPress={resend} disabled={busy}>
            <Text style={styles.link}>Send the code again</Text>
          </TouchableOpacity>
          <TouchableOpacity onPress={() => navigation.navigate('Login')}>
            <Text style={styles.link}>I already confirmed, go to sign in</Text>
          </TouchableOpacity>
        </ScrollView>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

export default enhancer(ConfirmEmail);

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
