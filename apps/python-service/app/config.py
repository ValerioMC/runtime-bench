from pydantic_settings import BaseSettings


class Settings(BaseSettings):
    database_url: str = "postgresql+asyncpg://bench:bench@localhost:5432/bench"
    db_schema: str = "python_bench"
    port: int = 8082

    model_config = {"env_file": ".env", "case_sensitive": False}


settings = Settings()
