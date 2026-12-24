from datetime import datetime
from typing import Optional

from pydantic import BaseModel, EmailStr, Field


class RegisterRequest(BaseModel):
    full_name: str = Field(..., min_length=2, max_length=100)
    username: str = Field(..., min_length=3, max_length=50)
    email: EmailStr
    password: str = Field(..., min_length=6, max_length=128)
    device_id: str = Field(..., min_length=4, max_length=128)
    device_name: str = Field(default="Android Device", max_length=128)
    platform: str = Field(default="android", max_length=32)


class LoginRequest(BaseModel):
    username_or_email: str = Field(..., min_length=1, max_length=255)
    password: str = Field(..., min_length=1, max_length=128)
    device_id: str = Field(..., min_length=4, max_length=128)
    device_name: str = Field(default="Android Device", max_length=128)
    platform: str = Field(default="android", max_length=32)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(..., min_length=10)
    device_id: str = Field(..., min_length=4, max_length=128)


class LogoutRequest(BaseModel):
    refresh_token: Optional[str] = None
    device_id: str = Field(..., min_length=4, max_length=128)


class ForgotPasswordRequest(BaseModel):
    email: EmailStr


class ResetPasswordRequest(BaseModel):
    email: EmailStr
    token: str = Field(..., min_length=4, max_length=128)
    new_password: str = Field(..., min_length=6, max_length=128)


class VerifyEmailRequest(BaseModel):
    email: EmailStr
    token: str = Field(..., min_length=4, max_length=128)


class TokenResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    user_id: str


class UserProfileResponse(BaseModel):
    id: str
    full_name: str
    username: str
    email: str
    is_email_verified: bool
    created_at: datetime


class DeviceSessionResponse(BaseModel):
    device_id: str
    device_name: str
    platform: str
    last_seen: datetime
    created_at: datetime
