<template>
  <div class="kc-panel p-6 space-y-4">
    <h1 class="kc-title text-2xl">Set up two-factor authentication</h1>
    <p>Protect your account with an authenticator app.</p>
    <p v-if="errorMessage" role="alert" class="kc-alert kc-alert-error">{{ errorMessage }}</p>
    <p v-if="complete" role="status">Authenticator verified successfully.</p>
    <button v-if="!factorId && !complete" :disabled="busy" class="kc-btn-primary" @click="enrol">Set up authenticator</button>
    <form v-if="factorId && !complete" class="space-y-4" @submit.prevent="verify">
      <p>Scan this QR code using your authenticator app.</p>
      <img :src="qrCode" alt="Authenticator enrolment QR code" width="220" height="220" />
      <label class="block">Six-digit code
        <input v-model="code" class="w-full border p-3" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" maxlength="6" required />
      </label>
      <button :disabled="busy" class="kc-btn-primary" type="submit">Verify authenticator</button>
    </form>
    <NuxtLink v-if="complete"  :to="useRoute().query.admin === '1' ? '/admin' : '/account/security'" class="kc-link">Continue</NuxtLink>
  </div>
</template>
<script setup lang="ts">
definePageMeta({ layout: "auth" });
useSeoMeta({ robots: "noindex, nofollow" });
const supabase = useSupabaseClient();
const factorId = ref("");
const qrCode = ref("");
const code = ref("");
const busy = ref(false);
const complete = ref(false);
const errorMessage = ref("");
const enrol = async () => {
  busy.value = true;
  errorMessage.value = "";
  try {
    const { data: user, error: userError } = await supabase.auth.getUser();
    if (userError || !user.user) { await navigateTo("/auth/signin?redirect=/auth/mfa-setup"); return; }
    const { data: factors, error: factorsError } = await supabase.auth.mfa.listFactors();
    if (factorsError) throw factorsError;
    if (factors.totp.some(f => f.status === "verified")) {
      errorMessage.value = "An authenticator is already registered. Contact support if you have lost access.";
      return;
    }
    for (const factor of factors.all.filter(f => f.status === "unverified")) {
      const { error } = await supabase.auth.mfa.unenroll({ factorId: factor.id });
      if (error) throw error;
    }
    const { data, error } = await supabase.auth.mfa.enroll({ factorType: "totp", friendlyName: "Kialla Computers" });
    if (error) throw error;
    factorId.value = data.id;
    qrCode.value = data.totp.qr_code;
  } catch { errorMessage.value = "Unable to start authenticator setup. Please try again."; }
  finally { busy.value = false; }
};
const verify = async () => {
  busy.value = true;
  errorMessage.value = "";
  try {
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: factorId.value, code: code.value.trim() });
    if (error) throw error;
    qrCode.value = "";
    code.value = "";
    complete.value = true;
  } catch { errorMessage.value = "Unable to verify the code. Please try again."; }
  finally { busy.value = false; }
};
</script>
