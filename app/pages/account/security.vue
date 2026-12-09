<template>
  <div class="kc-page">
    <NuxtLink to="/account" class="kc-link">Back to My Account</NuxtLink>
    <h1 class="kc-title mt-4 text-3xl">Account security</h1>
    <section class="kc-panel mt-6 p-6 space-y-4">
      <h2 class="text-xl font-bold">Two-factor authentication</h2>
      <p v-if="loading">Checking your security settings…</p>
      <p v-else-if="errorMessage" role="alert">{{ errorMessage }}</p>
      <template v-else>
        <p>{{ enabled ? "Authenticator app enabled" : "Authenticator app not configured" }}</p>
        <NuxtLink v-if="!enabled" to="/auth/mfa-setup" class="kc-btn-primary inline-block">Set up authenticator</NuxtLink>
        <p v-else>Keep access to your authenticator app. If you lose access, contact Kialla Computers support.</p>
      </template>
    </section>
  </div>
</template>
<script setup lang="ts">
useSeoMeta({ robots: "noindex, nofollow" });
const supabase = useSupabaseClient();
const loading = ref(true);
const enabled = ref(false);
const errorMessage = ref("");
onMounted(async () => {
  try {
    const { data: user, error: userError } = await supabase.auth.getUser();
    if (userError || !user.user) { await navigateTo("/auth/signin?redirect=/account/security"); return; }
    const { data, error } = await supabase.auth.mfa.listFactors();
    if (error) throw error;
    enabled.value = data.totp.some(f => f.status === "verified");
  } catch { errorMessage.value = "Unable to check security settings. Please try again."; }
  finally { loading.value = false; }
});
</script>
