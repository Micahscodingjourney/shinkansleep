import type { LineId } from "../types.js";

export interface DevicePlan {
  planId: string;
  line: LineId;
  /** ISO-8601 */
  normalWakeAt: string;
}

export interface Device {
  apnsToken: string;
  plans: DevicePlan[];
  updatedAt: string;
}

/** Storage abstraction so the in-memory store can be swapped for Redis/Postgres/etc. */
export interface DeviceStore {
  /** Replace the device's registration (plans list is authoritative). */
  upsert(device: Device): Promise<void>;
  get(apnsToken: string): Promise<Device | undefined>;
  list(): Promise<Device[]>;
  remove(apnsToken: string): Promise<void>;
  /** Number of registered devices. */
  size(): Promise<number>;
}

export class InMemoryDeviceStore implements DeviceStore {
  private readonly devices = new Map<string, Device>();
  async upsert(device: Device): Promise<void> {
    this.devices.set(device.apnsToken, structuredClone(device));
  }
  async get(apnsToken: string): Promise<Device | undefined> {
    const d = this.devices.get(apnsToken);
    return d ? structuredClone(d) : undefined;
  }
  async list(): Promise<Device[]> {
    return [...this.devices.values()].map((d) => structuredClone(d));
  }
  async remove(apnsToken: string): Promise<void> {
    this.devices.delete(apnsToken);
  }
  async size(): Promise<number> {
    return this.devices.size;
  }
}
