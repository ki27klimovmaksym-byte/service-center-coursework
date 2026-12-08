from decimal import Decimal
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StringConstraints


OrderStatus = Literal["RECEIVED", "DIAGNOSIS", "WAITING_PARTS", "IN_REPAIR", "READY", "ISSUED", "CANCELLED"]
NonBlank = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]
DatabaseId = Annotated[int, Field(gt=0, le=9223372036854775807)]
PositiveDatabaseInteger = Annotated[int, Field(gt=0, le=2147483647)]
Money = Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=2)]


class WriteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")


class OrderCreate(WriteRequest):
    device_id: DatabaseId
    client_id: DatabaseId
    complaint: NonBlank
    assigned_master_id: DatabaseId | None = None


class OrderPatch(WriteRequest):
    status: OrderStatus | None = None
    expected_version: PositiveDatabaseInteger
    assigned_master_id: DatabaseId | None = None


class ReservePart(WriteRequest):
    part_id: DatabaseId
    quantity: PositiveDatabaseInteger


class ReleasePart(WriteRequest):
    reason: NonBlank


class EstimateItem(WriteRequest):
    position_type: Literal["SERVICE", "PART"]
    service_id: DatabaseId | None = None
    part_id: DatabaseId | None = None
    quantity: PositiveDatabaseInteger
    unit_price: Money | None = None


class EstimateCreate(WriteRequest):
    comment: NonBlank
    items: Annotated[list[EstimateItem], Field(min_length=1)]


class WarrantyBatch(WriteRequest):
    batch_id: DatabaseId
    qty: PositiveDatabaseInteger


class WarrantyClaim(OrderCreate):
    repair_part_id: DatabaseId | None = None
    repair_service_id: DatabaseId | None = None
    claimed_qty: PositiveDatabaseInteger = 1
    batches: Annotated[list[WarrantyBatch], Field(min_length=1, max_length=100)] | None = None

class EstimateItemPatch(WriteRequest):
    quantity: PositiveDatabaseInteger | None = None
    unit_price: Money | None = None

class StockReceipt(ReservePart):
    supplier: NonBlank
    invoice_number: NonBlank
    received_at: AwareDatetime
    purchase_cost: Money
