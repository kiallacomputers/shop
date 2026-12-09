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
        <div v-else class="space-y-3">
          <p>Keep recovery codes somewhere safe and offline. Generating new codes invalidates all previous codes.</p>
          <button class="kc-btn-secondary" :disabled="busy" @click="generateCodes">Generate recovery codes</button>
          <p v-if="codeError" role="alert">{{ codeError }}</p>
          <div v-if="codes.length" class="space-y-3">
            <p class="font-bold">Save these now. They will not be displayed again.</p>
            <pre class="whitespace-pre-wrap break-all">{{ codes.join('\n') }}</pre>
            <button class="kc-btn-secondary" @click="downloadCodes">Save recovery codes</button>
            <button class="kc-btn-secondary" @click="codes = []">Hide codes</button>
          </div>
        </div>
      </template>
    </section>
  </div>
</template>
<script setup lang="ts">
useSeoMeta({ robots: "noindex, nofollow" });
const supabase = useSupabaseClient();
const codes = ref<string[]>([]);
const busy = ref(false);
const codeError = ref("");
async function generateCodes() {
  if (!window.confirm("Generate new recovery codes? All previous codes will stop working.")) return;
  busy.value = true;
  codeError.value = "";
  codes.value = [];
  try {
    const result = await $fetch<{ codes: string[] }>("/api/auth/mfa/recovery-codes", { method: "POST" });
    codes.value = result.codes;
  } catch { codeError.value = "Unable to generate codes. Sign in with your authenticator and try again."; }
  finally { busy.value = false; }
}
function downloadCodes() {
  const url = URL.createObjectURL(new Blob(["Kialla Computers recovery codes\n" + codes.value.join("\n")], { type: "text/plain" }));
  const link = document.createElement("a");
  link.href = url;
  link.download = "kialla-computers-recovery-codes.txt";
  link.click();
  URL.revokeObjectURL(url);
}
onBeforeUnmount(() => { codes.value = []; });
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
