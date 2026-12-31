<template>
  <div class="min-h-screen bg-[#f5f8fc] flex flex-col">
    <Header v-if="!isAdminPreview" />
    <aside v-if="holiday && !isAdminPreview" class="border-b border-amber-300 bg-amber-50 px-4 py-3 text-center text-sm text-slate-900" aria-label="Holiday trading">
      <strong class="block">{{ closureNotice }}</strong>
      Browse as usual and <NuxtLink to="/shoppingcart" class="font-bold underline">request an order from your cart</NuxtLink>. We’ll email you when we return. No payment is taken.
    </aside>
    <div class="flex-1"><slot /></div>
    <Footer v-if="!isAdminPreview" />
    <LazyChatWidget v-if="!isAdminPreview" hydrate-on-idle />
  </div>
</template>

<script setup lang="ts">
import { closureNotice } from '~~/shared/holiday.mjs'
const holiday = useHolidayMode()
const route = useRoute();
const isAdminPreview = computed(() => route.query.adminPreview === "1");
</script>
