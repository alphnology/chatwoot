/* global axios */
import ApiClient from '../../ApiClient';

class TelegramCallsAPI extends ApiClient {
  constructor() {
    super('telegram_calls', { accountScoped: true });
  }

  // Either conversationId, or contactId + inboxId. The response carries the voice gateway's answer.
  initiate({ conversationId, contactId, inboxId }, sdpOffer) {
    return axios
      .post(`${this.url}/initiate`, {
        conversation_id: conversationId,
        contact_id: contactId,
        inbox_id: inboxId,
        sdp_offer: sdpOffer,
      })
      .then(r => r.data);
  }

  // Sends the browser's offer; the response carries the voice gateway's answer
  accept(callId, sdpOffer) {
    return axios
      .post(`${this.url}/${callId}/accept`, { sdp_offer: sdpOffer })
      .then(r => r.data);
  }

  reject(callId) {
    return axios.post(`${this.url}/${callId}/reject`).then(r => r.data);
  }

  dismiss(callId) {
    return axios.post(`${this.url}/${callId}/dismiss`);
  }

  terminate(callId) {
    return axios.post(`${this.url}/${callId}/terminate`).then(r => r.data);
  }
}

export default new TelegramCallsAPI();
