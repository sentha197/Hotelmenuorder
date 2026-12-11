import { messageFromJson, trackingFromJson, type DeliveryMessage, type DeliveryTracking } from '../core/delivery';
import type { ApiClient } from './api';

type Json = Record<string, unknown>;

const id = (orderId: string) => encodeURIComponent(orderId);

/** The customer's side of a delivery order, with the guest session. */
export class DeliveryService {
  constructor(private readonly api: ApiClient) {}

  async tracking(orderId: string): Promise<DeliveryTracking> {
    return trackingFromJson(await this.api.get<Json>(`/orders/${id(orderId)}/tracking`));
  }

  /** Confirms the order arrived and rates the partner (1 to 5). */
  async confirmAndRate(orderId: string, rating: number, comment = ''): Promise<DeliveryTracking> {
    return trackingFromJson(await this.api.post<Json>(`/orders/${id(orderId)}/delivery-confirmation`, { rating, comment }));
  }

  async messages(orderId: string): Promise<DeliveryMessage[]> {
    return (await this.api.get<Json[]>(`/orders/${id(orderId)}/messages`)).map(messageFromJson);
  }

  async sendMessage(orderId: string, body: string): Promise<DeliveryMessage> {
    return messageFromJson(await this.api.post<Json>(`/orders/${id(orderId)}/messages`, { body }));
  }

  /** Tells the restaurant something went wrong with the delivery. */
  async reportIssue(orderId: string, body: string): Promise<DeliveryMessage> {
    return messageFromJson(await this.api.post<Json>(`/orders/${id(orderId)}/delivery-issues`, { body }));
  }
}
