<template>
 <main class="mx-auto max-w-6xl space-y-5 p-4 sm:p-7">
  <div class="flex flex-wrap items-end justify-between gap-4 print:hidden">
   <div>
    <NuxtLink to="/admin/accounting/invoices" class="text-sm font-bold text-blue-700">← Invoice register</NuxtLink>
    <h1 class="mt-3 text-3xl font-black text-slate-950">Customer statements</h1>
   </div>
   <button v-if="!account" :disabled="loading" @click="load">Refresh</button>
  </div>
  <p v-if="error" role="alert" class="rounded-lg bg-red-50 p-4 text-red-800">{{ error }}</p>
  <section v-if="!account" class="rounded-xl border bg-white p-5">
   <input v-model.trim="search" type="search" aria-label="Find a customer" placeholder="Search by customer name or email" class="mb-4 w-full rounded-lg border p-3 sm:max-w-md">
   <p v-if="loading" role="status">Loading accounts…</p>
   <p v-else-if="!filtered.length&&!error">No matching customer accounts.</p>
   <div v-for="a in filtered" :key="a.account" class="flex flex-wrap items-center gap-4 border-t py-4">
    <div class="min-w-0 grow break-words"><strong>{{a.customer_name||'Customer'}}</strong><p class="text-sm text-slate-500">{{a.email}}</p></div>
    <div class="text-right"><strong>{{money(a.owing)}} owing</strong><p class="text-sm text-slate-500">{{a.invoices}} {{a.invoices===1?'invoice':'invoices'}}</p></div>
    <button @click="openStatement(a,false)">Full history</button>
    <button v-if="a.owing>0" class="primary" @click="openStatement(a,true)">Outstanding only</button>
   </div>
  </section>
  <AdminAccountStatement v-else :account="account" :open-only="openOnly" @close="account='';load()" />
 </main>
</template>
<script setup lang="ts">
definePageMeta({layout:'admin',middleware:['admin','superadmin']})
type Account={account:string,customer_name:string,email:string,owing:number,invoices:number}
const {adminFetch}=useAdminFetch()
const accounts=ref<Account[]>([]),account=ref(''),openOnly=ref(false),loading=ref(false),search=ref(''),error=ref('')
const money=new Intl.NumberFormat('en-AU',{style:'currency',currency:'AUD'}).format
const filtered=computed(()=>accounts.value.filter(a=>[a.customer_name,a.email].join(' ').toLowerCase().includes(search.value.toLowerCase())))
function openStatement(a:Account,open:boolean){openOnly.value=open;account.value=a.account}
async function load(){
 loading.value=true;error.value='';accounts.value=[]
 try{accounts.value=await adminFetch<Account[]>('/api/admin/accounting/statement',{method:'POST',body:{action:'list'}})}
 catch{error.value='Unable to load accounts. Please refresh.'}
 finally{loading.value=false}
}
onMounted(load)
</script>
<style scoped>
button{border:1px solid #cdd8e7;border-radius:9px;padding:9px 13px;font-weight:700;color:#1954ac}
button.primary{background:#164ea9;color:white;border-color:#164ea9}
</style>
