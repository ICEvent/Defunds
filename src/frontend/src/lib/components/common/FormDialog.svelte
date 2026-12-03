<script>
  import { onMount } from 'svelte';

  export let label;
  export let busy = false;
  export let dismiss;

  let dialog;

  onMount(() => {
    dialog.showModal();
    return () => dialog.close();
  });

  function cancel(event) {
    event.preventDefault();
    if (!busy) dismiss();
  }
</script>

<dialog bind:this={dialog} aria-label={label} on:cancel={cancel}
  class="m-auto max-h-[calc(100dvh-2rem)] max-w-3xl overflow-auto overscroll-contain rounded-2xl border border-slate-200 bg-white p-4 text-slate-950 shadow-xl sm:p-6">
  <slot />
</dialog>

<style>
  dialog { width: calc(100% - 2rem); }
  dialog::backdrop { background: rgb(15 23 42 / 55%); }
  :global(html:has(dialog:modal)) { overflow: hidden; }
</style>
