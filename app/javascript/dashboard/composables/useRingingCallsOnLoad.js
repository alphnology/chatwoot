import { computed, watch } from 'vue';
import { useStore } from 'vuex';
import { useAccount } from 'dashboard/composables/useAccount';
import { CALL_FEATURES } from 'dashboard/featureFlags';
import { loadRingingCalls } from 'dashboard/helper/voice';

// Restores the cards of calls ringing as the page loads, for accounts with voice. A failed
// load leaves the card to the call's next update.
export function useRingingCallsOnLoad() {
  const store = useStore();
  const { accountId } = useAccount();

  const isVoiceEnabled = computed(() =>
    CALL_FEATURES.some(flag =>
      store.getters['accounts/isFeatureEnabledonAccount'](accountId.value, flag)
    )
  );

  watch(
    isVoiceEnabled,
    enabled => {
      if (enabled)
        loadRingingCalls(store.getters.getCurrentUserID).catch(() => {});
    },
    { immediate: true }
  );
}
