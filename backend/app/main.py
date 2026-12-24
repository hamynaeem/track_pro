from datetime import datetime, timedelta, timezone

from fastapi import Depends, FastAPI, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import or_
from sqlalchemy.orm import Session

from .database import Base, engine, get_db
from .models import AuthCode, DeviceSession, User
from .schemas import (
    DeviceSessionResponse,
    ForgotPasswordRequest,
    LoginRequest,
    LogoutRequest,
    RefreshRequest,
    RegisterRequest,
    ResetPasswordRequest,
    TokenResponse,
    UserProfileResponse,
    VerifyEmailRequest,
)
from .security import (
    check_login_rate_limit,
    create_access_token,
    decode_access_token,
    generate_one_time_code,
    generate_refresh_token,
    hash_password,
    hash_token,
    record_login_attempt,
    refresh_expiry,
    verify_password,
)

Base.metadata.create_all(bind=engine)

app = FastAPI(title="TrackPro Vault Auth API", version="1.0.0")
bearer_scheme = HTTPBearer(auto_error=False)


def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: Session = Depends(get_db),
) -> User:
    if credentials is None or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing authentication token",
        )
    payload = decode_access_token(credentials.credentials)
    if payload is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired access token",
        )
    user_id = payload.get("sub")
    user = db.query(User).filter(User.id == user_id, User.is_active.is_(True)).first()
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User not found or inactive",
        )
    return user


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/auth/register", response_model=TokenResponse, status_code=status.HTTP_201_CREATED)
def register(payload: RegisterRequest, db: Session = Depends(get_db)):
    email = payload.email.strip().lower()
    username = payload.username.strip()
    if db.query(User).filter(User.email == email).first():
        raise HTTPException(status_code=400, detail="Email is already registered")
    if db.query(User).filter(User.username.ilike(username)).first():
        raise HTTPException(status_code=400, detail="Username is already taken")

    user = User(
        full_name=payload.full_name.strip(),
        username=username,
        email=email,
        password_hash=hash_password(payload.password),
    )
    db.add(user)
    db.flush()

    raw_refresh = generate_refresh_token()
    session = DeviceSession(
        user_id=user.id,
        device_id=payload.device_id,
        device_name=payload.device_name,
        platform=payload.platform,
        refresh_token_hash=hash_token(raw_refresh),
        expires_at=refresh_expiry(),
    )
    db.add(session)
    db.commit()

    access = create_access_token(user.id, payload.device_id)
    return TokenResponse(
        access_token=access,
        refresh_token=raw_refresh,
        user_id=user.id,
    )


@app.post("/auth/login", response_model=TokenResponse)
def login(payload: LoginRequest, request: Request, db: Session = Depends(get_db)):
    ident = payload.username_or_email.strip()
    rate_key = f"{request.client.host if request.client else 'unknown'}:{ident.lower()}"
    check_login_rate_limit(rate_key)
    record_login_attempt(rate_key)

    user = (
        db.query(User)
        .filter(
            or_(
                User.email == ident.lower(),
                User.username.ilike(ident),
            )
        )
        .first()
    )
    if user is None or not verify_password(payload.password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid username/email or password",
        )
    if not user.is_active:
        raise HTTPException(status_code=403, detail="Account is disabled")

    raw_refresh = generate_refresh_token()
    existing_session = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.user_id == user.id,
            DeviceSession.device_id == payload.device_id,
        )
        .first()
    )
    now = datetime.now(timezone.utc)
    if existing_session:
        existing_session.refresh_token_hash = hash_token(raw_refresh)
        existing_session.device_name = payload.device_name
        existing_session.platform = payload.platform
        existing_session.is_revoked = False
        existing_session.expires_at = refresh_expiry()
        existing_session.last_seen = now
    else:
        db.add(
            DeviceSession(
                user_id=user.id,
                device_id=payload.device_id,
                device_name=payload.device_name,
                platform=payload.platform,
                refresh_token_hash=hash_token(raw_refresh),
                expires_at=refresh_expiry(),
                last_seen=now,
            )
        )
    db.commit()

    access = create_access_token(user.id, payload.device_id)
    return TokenResponse(
        access_token=access,
        refresh_token=raw_refresh,
        user_id=user.id,
    )


@app.post("/auth/refresh", response_model=TokenResponse)
def refresh_token(payload: RefreshRequest, db: Session = Depends(get_db)):
    token_hash = hash_token(payload.refresh_token)
    session = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.device_id == payload.device_id,
            DeviceSession.refresh_token_hash == token_hash,
            DeviceSession.is_revoked.is_(False),
        )
        .first()
    )
    now = datetime.now(timezone.utc)
    if session is None or session.expires_at < now:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired refresh token",
        )

    new_refresh = generate_refresh_token()
    session.refresh_token_hash = hash_token(new_refresh)
    session.expires_at = refresh_expiry()
    session.last_seen = now
    db.commit()

    access = create_access_token(session.user_id, session.device_id)
    return TokenResponse(
        access_token=access,
        refresh_token=new_refresh,
        user_id=session.user_id,
    )


@app.post("/auth/logout")
def logout(
    payload: LogoutRequest,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.user_id == user.id,
            DeviceSession.device_id == payload.device_id,
        )
        .first()
    )
    if session:
        session.is_revoked = True
        db.commit()
    return {"message": "Logged out from this device"}


@app.post("/auth/forgot-password")
def forgot_password(payload: ForgotPasswordRequest, db: Session = Depends(get_db)):
    email = payload.email.strip().lower()
    user = db.query(User).filter(User.email == email).first()
    if user:
        code = generate_one_time_code()
        db.add(
            AuthCode(
                user_id=user.id,
                purpose="reset_password",
                code_hash=hash_token(code),
                expires_at=datetime.now(timezone.utc) + timedelta(minutes=15),
            )
        )
        db.commit()
        # Connect your SMTP / email provider here to send `code` to `user.email`.
    return {"message": "If the email exists, a password reset code has been sent."}


@app.post("/auth/reset-password")
def reset_password(payload: ResetPasswordRequest, db: Session = Depends(get_db)):
    email = payload.email.strip().lower()
    user = db.query(User).filter(User.email == email).first()
    if not user:
        raise HTTPException(status_code=400, detail="Invalid email or reset code")

    now = datetime.now(timezone.utc)
    record = (
        db.query(AuthCode)
        .filter(
            AuthCode.user_id == user.id,
            AuthCode.purpose == "reset_password",
            AuthCode.code_hash == hash_token(payload.token.strip()),
            AuthCode.used.is_(False),
            AuthCode.expires_at >= now,
        )
        .first()
    )
    if not record:
        raise HTTPException(status_code=400, detail="Invalid or expired reset code")

    record.used = True
    user.password_hash = hash_password(payload.new_password)
    db.commit()
    return {"message": "Password reset successful"}


@app.post("/auth/verify-email")
def verify_email(payload: VerifyEmailRequest, db: Session = Depends(get_db)):
    email = payload.email.strip().lower()
    user = db.query(User).filter(User.email == email).first()
    if not user:
        raise HTTPException(status_code=400, detail="Invalid email or verification code")

    now = datetime.now(timezone.utc)
    record = (
        db.query(AuthCode)
        .filter(
            AuthCode.user_id == user.id,
            AuthCode.purpose == "verify_email",
            AuthCode.code_hash == hash_token(payload.token.strip()),
            AuthCode.used.is_(False),
            AuthCode.expires_at >= now,
        )
        .first()
    )
    if not record:
        raise HTTPException(status_code=400, detail="Invalid or expired verification code")

    record.used = True
    user.is_email_verified = True
    db.commit()
    return {"message": "Email verified successfully"}


@app.get("/users/me", response_model=UserProfileResponse)
def get_me(user: User = Depends(get_current_user)):
    return UserProfileResponse(
        id=user.id,
        full_name=user.full_name,
        username=user.username,
        email=user.email,
        is_email_verified=user.is_email_verified,
        created_at=user.created_at,
    )


@app.get("/devices", response_model=list[DeviceSessionResponse])
def list_devices(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    sessions = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.user_id == user.id,
            DeviceSession.is_revoked.is_(False),
        )
        .order_by(DeviceSession.last_seen.desc())
        .all()
    )
    return [
        DeviceSessionResponse(
            device_id=s.device_id,
            device_name=s.device_name,
            platform=s.platform,
            last_seen=s.last_seen,
            created_at=s.created_at,
        )
        for s in sessions
    ]


@app.delete("/devices/{device_id}")
def revoke_device(
    device_id: str,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    session = (
        db.query(DeviceSession)
        .filter(
            DeviceSession.user_id == user.id,
            DeviceSession.device_id == device_id,
        )
        .first()
    )
    if not session:
        raise HTTPException(status_code=404, detail="Device session not found")
    session.is_revoked = True
    db.commit()
    return {"message": "Device session revoked"}
